defmodule SamgitaWeb.CLISessionsFunctionalTest do
  use SamgitaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Samgita.DomainFixtures
  alias Samgita.{CLIProviders, Principal, Repositories}

  defmodule Host do
    def request(_, method, params) do
      Agent.get_and_update(__MODULE__, fn state ->
        snapshot =
          case method do
            "open" ->
              Map.merge(Map.take(params, ~w(session_id instance_id)), %{
                "native_id" => "local-27",
                "generation" => "generation-1",
                "cursor" => 1,
                "status" => "ready",
                "items" => [],
                "pending" => [],
                "capabilities" => %{"prompt" => true, "cancel" => true}
              })

            "sync" ->
              state.snapshot

            "prompt" ->
              Map.merge(state.snapshot, %{
                "status" => "running",
                "cursor" => 2,
                "command_id" => params["command_id"],
                "items" => [%{"id" => "input", "kind" => "user", "text" => params["text"]}]
              })

            "cancel" ->
              Map.merge(state.snapshot, %{"status" => "ready", "cursor" => 3, "command_id" => nil})
          end

        {{:ok, snapshot}, %{snapshot: snapshot, methods: [method | state.methods]}}
      end)
    end
  end

  setup do
    old = Application.get_env(:samgita, :cli_host_client)
    Application.put_env(:samgita, :cli_host_client, Host)

    start_supervised!(%{
      id: Host,
      start: {Agent, :start_link, [fn -> %{snapshot: nil, methods: []} end, [name: Host]]}
    })

    on_exit(fn ->
      if old,
        do: Application.put_env(:samgita, :cli_host_client, old),
        else: Application.delete_env(:samgita, :cli_host_client)
    end)

    :ok
  end

  test "Hosts settings register a host and two independently named presets", %{conn: conn} do
    {:ok, view, _} = live(conn, "/settings?section=hosts")

    view
    |> form("#provider-host-form",
      host: %{name: "Development laptop", socket_path: "/tmp/fixture-host.sock"}
    )
    |> render_submit()

    assert has_element?(view, "#section-hosts h3", "Development laptop")

    for name <- ["Personal CLI", "Work CLI"] do
      view
      |> form("#provider-instance-form",
        instance: %{profile: "claude-code", name: name, account_version: "demo-v1"}
      )
      |> render_submit()
    end

    assert has_element?(view, "#section-hosts li", "Personal CLI")
    assert has_element?(view, "#section-hosts li", "Work CLI")
  end

  test "diff items retain the path and both versions in the chat transcript" do
    snapshot = %{
      "items" => [
        %{
          "id" => "diff-0",
          "kind" => "diff",
          "path" => "README",
          "old_text" => "v1",
          "new_text" => "v2"
        }
      ]
    }

    assert [
             %{
               "id" => "diff-0",
               "tools" => [%{"path" => "README", "old_text" => "v1", "new_text" => "v2"}]
             }
           ] =
             SamgitaWeb.SessionsLive.ACP.messages(snapshot, "Fixture CLI", false)
  end

  test "operator selects a checkout, starts a turn, reattaches and stops the original turn", %{
    conn: conn
  } do
    project = project_fixture()

    {:ok, _association} =
      Repositories.associate(
        Principal.operator(),
        project["id"],
        command(%{
          "expected_version" => project["version"],
          "kind" => "local",
          "display_name" => "Docs",
          "role" => "documentation"
        })
      )

    {:ok, h} =
      CLIProviders.create_host(%{
        "name" => "Fixture host",
        "transport" => "unix",
        "socket_path" => "/tmp/samgita-fixture.sock"
      })

    {:ok, i} =
      CLIProviders.create_instance(%{
        "name" => "Fixture instance",
        "profile" => "antigravity",
        "host_id" => h.id,
        "enabled" => true,
        "account_version" => "demo"
      })

    {:ok, project_view, _} = live(conn, "/projects/#{project["id"]}")

    project_view
    |> form("#bind-cli-workspace", workspace: %{path: "/work/docs", instance_ids: [i.id]})
    |> render_submit()

    assert has_element?(
             project_view,
             "#new-cli-session option[selected]",
             "Fixture host · /work/docs"
           )

    assert has_element?(project_view, "#new-cli-session option[selected]", "Fixture instance")
    project_view |> form("#new-cli-session") |> render_submit()
    %{sessions: [session]} = CLIProviders.project_catalog(project["id"])
    assert_redirect(project_view, "/sessions/#{session.id}")

    {:ok, view, _} = live(conn, "/sessions/#{session.id}")
    render_async(view)
    assert_push_event(view, "chat:event", %{admission: %{canSubmit: true}})
    id = Ecto.UUID.generate()

    render_hook(view, "chat.send", %{
      "text" => "Inspect readme",
      "generation" => "generation-1",
      "command_id" => id
    })

    assert_push_event(view, "chat:event", %{
      runtime: %{active: true},
      messages: [%{"content" => "Inspect readme"}]
    })

    GenServer.stop(view.pid)

    {:ok, attached, _} = live(conn, "/sessions/#{session.id}")
    render_async(attached)

    assert_push_event(attached, "chat:event", %{
      admission: %{canSubmit: false},
      runtime: %{active: true}
    })

    render_hook(attached, "chat.stop", %{
      "generation" => "generation-1",
      "turn_id" => id,
      "command_id" => Ecto.UUID.generate()
    })

    assert_push_event(attached, "chat:event", %{runtime: %{active: false}})
    methods = Agent.get(Host, & &1.methods)
    assert Enum.count(methods, &(&1 == "open")) == 1
    assert Enum.count(methods, &(&1 == "prompt")) == 1
    assert Enum.count(methods, &(&1 == "cancel")) == 1
  end
end
