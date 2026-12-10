defmodule SamgitaCliHost.HostFunctionalTest do
  use ExUnit.Case, async: false
  alias SamgitaCliHost.{Config, Listener, Store}

  setup context do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "cli-host-" <> Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
      )

    File.mkdir!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    File.chmod!(tmp, 0o700)
    fixture = Path.expand("fixtures/acp_peer.py", __DIR__)
    executable = Path.join(tmp, "fixture")

    File.write!(
      executable,
      "#!#{System.find_executable("sh")}\nexec '#{System.find_executable("python3")}' '#{fixture}'\n"
    )

    File.chmod!(executable, 0o700)
    path = Path.join(tmp, "config.json")

    preset = %{
      "profile" => "antigravity",
      "account_version" => "v1",
      "config_dir" => tmp,
      "environment" => %{"FIXTURE_ACTION" => Map.get(context, :fixture_action, "")},
      "executable" => executable
    }

    socket = Path.join(tmp, "host.sock")
    dir = Path.join(tmp, "state")

    File.write!(
      path,
      JSON.encode!(%{
        "state_dir" => dir,
        "socket" => socket,
        "roots" => [tmp],
        "instances" => %{"dev" => preset}
      })
    )

    config = Config.load!(path)
    start_supervised!({Listener, config})

    binding = %{
      "session_id" => "s-#{System.unique_integer([:positive])}",
      "workspace" => tmp,
      "instance_id" => "dev",
      "account_version" => "v1",
      "profile" => "antigravity"
    }

    # Stop the session before ExUnit disposes of the fixture directories.
    on_exit(fn ->
      for {pid, _} <- Registry.lookup(SamgitaCliHost.Registry, binding["session_id"]) do
        DynamicSupervisor.terminate_child(SamgitaCliHost.Sessions, pid)
      end
    end)

    {:ok, socket: socket, binding: binding, dir: dir}
  end

  test "lost connections attach to one running turn; stopping keeps its final item and receipt",
       ctx do
    assert %{"result" => %{"protocol_version" => 1}} = call(ctx, "probe")
    assert %{"result" => %{"status" => "opening"}} = call(ctx, "open")
    ready = poll(ctx, &(&1["status"] == "ready"))
    gen = ready["generation"]
    submit = %{"generation" => gen, "command_id" => "c1", "text" => "hold"}
    assert %{"result" => %{"status" => "running"}} = call(ctx, "prompt", submit)

    assert %{"result" => %{"receipt" => %{"status" => "possibly_sent"}}} =
             call(ctx, "prompt", submit)

    assert %{"items" => [%{"text" => "hold"}, %{"text" => "working"}]} =
             poll(ctx, &(length(&1["items"]) == 2))

    assert %{"result" => %{"status" => "stopping"}} =
             call(ctx, "cancel", %{"generation" => gen, "turn_id" => "c1"})

    done = poll(ctx, &(&1["status"] == "ready"))
    assert done["stop_reason"] == "cancelled"
    assert Enum.at(done["items"], 1)["text"] == "working tail"
    assert %{"result" => %{"receipt" => %{"status" => "completed"}}} = call(ctx, "prompt", submit)

    assert %{"result" => %{"status" => "running"}} =
             call(ctx, "prompt", %{submit | "command_id" => "c2", "text" => "hello"})

    again = poll(ctx, &(&1["status"] == "ready"))
    assert Enum.any?(again["items"], &(&1["kind"] == "diff" and &1["new_text"] == "new"))
    assert again["generation"] == gen
  end

  test "a persisted command survives owner loss before stdio dispatch and can only be reconciled",
       ctx do
    call(ctx, "open")
    ready = poll(ctx, &(&1["status"] == "ready"))
    [{session, _}] = Registry.lookup(SamgitaCliHost.Registry, ctx.binding["session_id"])
    driver = :sys.get_state(session).driver
    driver_monitor = Process.monitor(driver)
    :ok = :sys.suspend(driver)
    submit = %{"generation" => ready["generation"], "command_id" => "lost", "text" => "hold"}
    request = Task.async(fn -> call(ctx, "prompt", submit) end)

    wait_for(fn ->
      case Store.read(ctx.dir, "session-" <> ctx.binding["session_id"]) do
        {:ok, %{"active" => %{"id" => "lost"}}} -> true
        _ -> false
      end
    end)

    mon = Process.monitor(session)
    Process.exit(session, :kill)
    assert_receive {:DOWN, ^mon, :process, ^session, :killed}
    assert %{"error" => %{}} = Task.await(request)
    assert_receive {:DOWN, ^driver_monitor, :process, ^driver, _}, 2000

    recovered = poll(ctx, &(&1["status"] == "uncertain"))
    assert recovered["generation"] != ready["generation"]
    assert recovered["command_id"] == "lost" and recovered["can_recover"]

    assert %{"result" => %{"receipt" => %{"status" => "possibly_sent"}}} =
             call(ctx, "prompt", %{submit | "generation" => recovered["generation"]})

    assert %{"result" => %{"status" => "opening"}} =
             call(ctx, "recover", %{"generation" => recovered["generation"]})

    loaded = poll(ctx, &(&1["status"] == "uncertain"))
    refute loaded["can_recover"]
    assert Enum.map(loaded["items"], & &1["text"]) == ["old question", "old answer"]

    assert %{"result" => %{"status" => "ready"}} =
             call(ctx, "reconcile", %{
               "generation" => loaded["generation"],
               "command_id" => "lost"
             })

    assert %{"result" => %{"receipt" => %{"status" => "acknowledged"}}} =
             call(ctx, "prompt", %{submit | "generation" => loaded["generation"]})
  end

  test "bounded replay replaces an old cursor with a full snapshot", ctx do
    call(ctx, "open")
    ready = poll(ctx, &(&1["status"] == "ready"))

    Enum.each(1..2, fn n ->
      %{"result" => _} =
        call(ctx, "prompt", %{
          "generation" => ready["generation"],
          "command_id" => "b#{n}",
          "text" => "burst"
        })

      poll(ctx, &(&1["status"] == "ready"))
    end)

    %{"result" => s} =
      call(ctx, "sync", %{"generation" => ready["generation"], "cursor" => ready["cursor"]})

    assert s["gap"] and length(s["items"]) == 4

    %{"result" => exact} =
      call(ctx, "sync", %{"generation" => s["generation"], "cursor" => s["cursor"]})

    refute exact["gap"]
    assert exact["items"] == s["items"]
  end

  @tag fixture_action: "resume_only"
  test "a resume-only peer restores its checkpoint and preserves prior messages on the next turn",
       ctx do
    call(ctx, "open")
    ready = poll(ctx, &(&1["status"] == "ready"))
    refute ready["capabilities"]["load"]
    assert ready["capabilities"]["resume"]

    call(ctx, "prompt", %{
      "generation" => ready["generation"],
      "command_id" => "first",
      "text" => "before"
    })

    before = poll(ctx, &(&1["status"] == "ready"))
    %{"result" => closed} = call(ctx, "close", %{"generation" => before["generation"]})
    assert closed["can_recover"]
    call(ctx, "recover", %{"generation" => closed["generation"]})
    resumed = poll(ctx, &(&1["status"] == "ready"))
    assert resumed["generation"] != closed["generation"]
    assert resumed["native_id"] == before["native_id"]
    assert resumed["items"] == before["items"]

    call(ctx, "prompt", %{
      "generation" => resumed["generation"],
      "command_id" => "second",
      "text" => "after"
    })

    done = poll(ctx, &(&1["status"] == "ready"))
    assert Enum.take(done["items"], length(before["items"])) == before["items"]
    assert Enum.any?(done["items"], &(&1["text"] == "echo after"))
  end

  defp poll(ctx, predicate) do
    wait_for(fn ->
      case call(ctx, "sync") do
        %{"result" => s} -> if predicate.(s), do: s
        _ -> nil
      end
    end)
  end

  defp wait_for(fun, tries \\ 200)
  defp wait_for(_, 0), do: flunk("timed out waiting for the fixture")

  defp wait_for(fun, tries) do
    case fun.() do
      result when result not in [nil, false] ->
        result

      _ ->
        Process.sleep(10)
        wait_for(fun, tries - 1)
    end
  end

  defp call(ctx, method, params \\ %{}) do
    {:ok, socket} =
      :gen_tcp.connect(
        {:local, String.to_charlist(ctx.socket)},
        0,
        [:binary, active: false, packet: :line],
        1000
      )

    req = %{
      "v" => 1,
      "capability" => "cli_sessions.v1",
      "id" => "r",
      "method" => method,
      "params" => Map.merge(ctx.binding, params)
    }

    :ok = :gen_tcp.send(socket, [JSON.encode!(req), "\n"])
    {:ok, line} = :gen_tcp.recv(socket, 0, 5000)
    :gen_tcp.close(socket)
    JSON.decode!(line)
  end
end
