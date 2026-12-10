defmodule Samgita.CLIProvidersFunctionalTest do
  use Samgita.DataCase, async: false
  import Samgita.DomainFixtures
  alias Samgita.{CLIProviders, Principal, Repositories}

  test "sessions with the same native ID are indexed under their original host and instance" do
    project = project_fixture()

    {:ok, association} =
      Repositories.associate(
        Principal.operator(),
        project["id"],
        command(%{"display_name" => "Platform", "expected_version" => project["version"]})
      )

    sessions =
      for name <- ~w(desktop laptop) do
        dir = System.tmp_dir!()
        path = Path.join(dir, "samgita-catalog-#{Ecto.UUID.generate()}.sock")

        {:ok, listener} =
          :gen_tcp.listen(0, [
            :binary,
            active: false,
            packet: :line,
            ip: {:local, to_charlist(path)}
          ])

        on_exit(fn -> File.rm(path) end)
        server = Task.async(fn -> reply(listener) end)

        {:ok, host} =
          CLIProviders.create_host(%{name: name, transport: "unix", socket_path: path})

        {:ok, instance} =
          CLIProviders.create_instance(%{
            name: "local",
            host_id: host.id,
            profile: "claude-code",
            enabled: true,
            account_version: "fixture-v1"
          })

        {:ok, workspace} =
          CLIProviders.create_workspace(project["id"], %{
            repository_id: association["repository_id"],
            path: "/work/app",
            host_id: host.id,
            instance_ids: [instance.id],
            default_instance_id: instance.id
          })

        {:ok, session} = CLIProviders.open(project["id"], workspace.id, instance.id)
        assert Task.await(server) == {session.id, instance.id}
        :gen_tcp.close(listener)
        assert session.native_id == "identical-native-id"
        {session, instance}
      end

    [{a, first}, {b, second}] = sessions
    assert a.id != b.id
    assert {:ok, _} = CLIProviders.set_enabled(first.id, false)
    assert Enum.find(CLIProviders.list_instances(), &(&1.id == second.id)).enabled
    catalog = CLIProviders.project_catalog(project["id"])
    assert Enum.sort(Enum.map(catalog.sessions, & &1.id)) == Enum.sort([a.id, b.id])
    assert catalog.repositories == [{association["repository_id"], "Platform"}]
  end

  defp reply(listener) do
    {:ok, socket} = :gen_tcp.accept(listener, 2000)
    {:ok, line} = :gen_tcp.recv(socket, 0, 2000)

    %{
      "v" => 1,
      "capability" => "cli_sessions.v1",
      "method" => "open",
      "id" => id,
      "params" => params
    } = Jason.decode!(line)

    result =
      Map.merge(Map.take(params, ["session_id", "instance_id"]), %{
        "native_id" => "identical-native-id",
        "generation" => "generation-1",
        "status" => "ready",
        "cursor" => 1
      })

    :ok =
      :gen_tcp.send(socket, [
        Jason.encode!(%{v: 1, capability: "cli_sessions.v1", id: id, result: result}),
        "\n"
      ])

    :gen_tcp.close(socket)
    {params["session_id"], params["instance_id"]}
  end
end
