defmodule SamgitaCliHost.HostBindingPolicyTest do
  use ExUnit.Case, async: false
  alias SamgitaCliHost.{Config, Session}

  @moduletag :security
  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    File.chmod!(tmp, 0o700)
    checkout = Path.join(tmp, "checkout")
    File.mkdir!(checkout)
    fixture = Path.expand("fixtures/acp_peer.py", __DIR__)
    shim = Path.join(tmp, "fixture")

    File.write!(
      shim,
      "#!#{System.find_executable("sh")}\nexec '#{System.find_executable("python3")}' '#{fixture}'\n"
    )

    File.chmod!(shim, 0o700)

    instances =
      Map.new(["left", "right"], fn id ->
        home = Path.join(tmp, id)
        File.mkdir!(home)

        {id,
         %{
           "profile" => "claude-code",
           "account_version" => "v1",
           "config_dir" => home,
           "executable" => shim,
           "environment" => %{"FIXTURE_MARKER" => id}
         }}
      end)

    path = Path.join(tmp, "config.json")

    File.write!(
      path,
      JSON.encode!(%{
        "roots" => [checkout],
        "state_dir" => Path.join(tmp, "journal"),
        "socket" => Path.join(tmp, "host.sock"),
        "instances" => instances
      })
    )

    config = Config.load!(path)

    bindings =
      Map.new(instances, fn {id, _} ->
        sid = "s-#{System.unique_integer([:positive])}"

        on_exit(fn ->
          for {pid, _} <- Registry.lookup(SamgitaCliHost.Registry, sid),
              do: DynamicSupervisor.terminate_child(SamgitaCliHost.Sessions, pid)
        end)

        {id,
         %{
           "instance_id" => id,
           "session_id" => sid,
           "account_version" => "v1",
           "workspace" => checkout,
           "profile" => "claude-code"
         }}
      end)

    {:ok, config: config, bindings: bindings, tmp: tmp, checkout: checkout}
  end

  test "two same-profile accounts isolate cwd, configuration, history and native request ownership",
       ctx do
    for id <- ["left", "right"] do
      assert {:ok, _} = request(ctx, id, "open")
      ready = poll(ctx, id, &(&1["status"] == "ready"))
      assert ready["native_id"] == "fixture-session"

      assert {:ok, _} =
               request(ctx, id, "prompt", %{
                 "generation" => ready["generation"],
                 "command_id" => "where",
                 "text" => "describe"
               })

      done = poll(ctx, id, &(&1["status"] == "ready"))
      expected = Enum.join([ctx.checkout, Path.join(ctx.tmp, id), id], "|")
      assert Enum.any?(done["items"], &(&1["text"] == expected))
    end

    left = poll(ctx, "left", &(&1["status"] == "ready"))

    assert {:error, :binding_changed} =
             Session.request(
               ctx.config,
               "sync",
               Map.put(ctx.bindings["right"], "session_id", left["session_id"])
             )

    assert {:ok, _} =
             request(ctx, "left", "prompt", %{
               "command_id" => "ask",
               "generation" => left["generation"],
               "text" => "ask"
             })

    pending = poll(ctx, "left", &(&1["pending"] != []))
    [card] = pending["pending"]
    assert card["request_id"] == 41
    assert Enum.map(card["options"], & &1["optionId"]) == ["apply-once", "keep-files"]

    fields =
      Map.merge(Map.take(card, ["request_id", "decision_id"]), %{
        "option_id" => "keep-files",
        "generation" => left["generation"]
      })

    assert {:error, :stale_generation} = request(ctx, "right", "decide", fields)

    responses =
      1..2
      |> Task.async_stream(fn _ -> request(ctx, "left", "decide", fields) end)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(responses, &match?({:ok, _}, &1)) == 1
    decided = poll(ctx, "left", &(&1["status"] == "ready"))
    assert Enum.any?(decided["items"], &(&1["text"] == "keep-files"))
    right = poll(ctx, "right", &(&1["status"] == "ready"))
    assert right["pending"] == []
    refute Enum.any?(right["items"], &(&1["text"] == "keep-files"))
  end

  test "a checkout symlink cannot select a directory outside the allowed roots", ctx do
    link = Path.join(ctx.checkout, "outside")
    File.ln_s!(Path.join(ctx.tmp, "right"), link)

    assert {:error, :invalid_workspace} =
             Session.request(ctx.config, "open", Map.put(ctx.bindings["left"], "workspace", link))
  end

  defp request(ctx, id, method, params \\ %{}),
    do: Session.request(ctx.config, method, Map.merge(ctx.bindings[id], params))

  defp poll(ctx, id, check, n \\ 200)
  defp poll(_, _, _, 0), do: flunk("fixture timeout")

  defp poll(ctx, id, check, n) do
    {:ok, snap} = request(ctx, id, "sync")

    if check.(snap),
      do: snap,
      else:
        (
          Process.sleep(10)
          poll(ctx, id, check, n - 1)
        )
  end
end
