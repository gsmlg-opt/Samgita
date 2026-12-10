defmodule SamgitaCliHost.ACPFunctionalTest do
  use ExUnit.Case, async: true
  alias SamgitaCliHost.{ACP, Profiles}

  setup_all do
    {:ok, _} = Application.ensure_all_started(:erlexec)
    :ok
  end

  defp options(opts \\ []) do
    Keyword.merge(
      [
        owner: self(),
        executable: System.find_executable("python3"),
        args: [Path.expand("fixtures/acp_peer.py", __DIR__)],
        cwd: System.tmp_dir!()
      ],
      opts
    )
  end

  defp new_session do
    {:ok, pid} = ACP.start_link(options())

    assert_receive {:acp, ^pid,
                    %{
                      "type" => "ready",
                      "native_id" => "fixture-session",
                      "config_options" => [%{"id" => "model"}]
                    }},
                   2_000

    pid
  end

  test "fixed entrypoints select per-session agy for HTTP MCP and one Grok command" do
    assert {:ok, {"/cli", ["acp"]}} = Profiles.command("antigravity", "/cli")

    assert {:ok, {"/cli", ["acp", "--process-per-session"]}} =
             Profiles.command("antigravity", "/cli", mcp_servers: [%{"type" => "http"}])

    assert {:ok, {"/cli", ["agent", "stdio"]}} = Profiles.command("grok-build", "/cli")

    assert {:ok, {"/cli", ["acp"]}} =
             Profiles.command("grok-build", "/cli", grok_entrypoint: "acp")

    assert {:ok, {"/cli", []}} = Profiles.command("claude-code", "/cli")
  end

  test "initialize-only probe reads protocol metadata with a noisy stderr" do
    assert {:ok,
            %{
              "protocol_version" => 1,
              "binary_version" => "1.2.3",
              "capabilities" => %{"load" => true, "http_mcp" => true}
            } = info} =
             ACP.probe(options())

    refute Map.has_key?(info, "native_id")
  end

  test "split and coalesced stdio frames deliver distinct multi-turn items, tools and diffs" do
    pid = new_session()

    ids =
      for text <- ["first", "second"] do
        assert :ok = ACP.prompt(pid, text)

        assert_receive {:acp, ^pid, %{"kind" => "assistant", "id" => item, "delta" => "echo "}},
                       1_000

        assert_receive {:acp, ^pid, %{"kind" => "assistant", "id" => ^item, "delta" => ^text}}
        assert_receive {:acp, ^pid, %{"kind" => "tool", "status" => "pending", "id" => tool_id}}

        assert_receive {:acp, ^pid,
                        %{"kind" => "tool", "status" => "completed", "id" => ^tool_id}}

        assert_receive {:acp, ^pid,
                        %{
                          "kind" => "diff",
                          "id" => diff_id,
                          "path" => "fixture.txt",
                          "old_text" => "old",
                          "new_text" => "new"
                        }}

        assert_receive {:acp, ^pid, %{"type" => "turn_end", "stop_reason" => "end_turn"}}
        [item, tool_id, diff_id]
      end

    assert length(Enum.uniq(List.flatten(ids))) == 6
  end

  test "unknown notifications and reverse methods preserve request correlation" do
    pid = new_session()
    assert :ok = ACP.prompt(pid, "unknown")
    assert_receive {:acp, ^pid, %{"type" => "turn_end", "stop_reason" => "end_turn"}}, 1_000
  end

  test "stopping the driver reaps its fixture OS process" do
    pid = new_session()
    assert :ok = ACP.prompt(pid, "pid")
    assert_receive {:acp, ^pid, %{"delta" => os_pid}}, 1_000
    assert Integer.parse(os_pid) |> elem(0) > 0
    GenServer.stop(pid)
    assert eventually_exited?(os_pid, 100)
  end

  defp eventually_exited?(pid, attempts) do
    case System.cmd("kill", ["-0", pid], stderr_to_stdout: true) do
      {_, 0} when attempts > 0 ->
        Process.sleep(20)
        eventually_exited?(pid, attempts - 1)

      {_, exit_status} ->
        exit_status != 0
    end
  end

  test "prompt remains active until the original response despite intervening cancellation" do
    pid = new_session()
    assert :ok = ACP.prompt(pid, "hold")
    assert_receive {:acp, ^pid, %{"kind" => "assistant", "delta" => "working"}}, 1_000
    assert {:error, :not_available} = ACP.prompt(pid, "duplicate")
    assert :ok = ACP.cancel(pid)
    assert_receive {:acp, ^pid, %{"delta" => " tail"}}, 1_000
    assert_receive {:acp, ^pid, %{"type" => "turn_end", "stop_reason" => "cancelled"}}
  end

  test "native load replays earlier items and completes without sending a prompt" do
    {:ok, pid} = ACP.start_link(options(native_id: "fixture-session"))
    assert_receive {:acp, ^pid, %{"kind" => "user", "delta" => "old question"}}, 2_000
    assert_receive {:acp, ^pid, %{"kind" => "assistant", "delta" => "old answer"}}
    assert_receive {:acp, ^pid, %{"type" => "ready", "native_id" => "fixture-session"}}
    refute_receive {:acp, ^pid, %{"type" => "turn_end"}}
  end

  test "resume-only CLI requires a trusted snapshot and emits no replay" do
    first = new_session()
    assert :ok = ACP.prompt(first, "first")
    assert_receive {:acp, ^first, %{"kind" => "assistant", "id" => old_id}}, 1_000
    assert_receive {:acp, ^first, %{"type" => "turn_end"}}
    GenServer.stop(first)

    opts = options(native_id: "fixture-session", env: %{"FIXTURE_ACTION" => "resume_only"})
    {:ok, unavailable} = ACP.start_link(opts)
    assert_receive {:acp, ^unavailable, %{"error" => "history_unavailable"}}, 2_000
    {:ok, resumed} = ACP.start_link([trusted_snapshot: true] ++ opts)

    assert_receive {:acp, ^resumed,
                    %{
                      "type" => "ready",
                      "recovery_mode" => "resume",
                      "native_id" => "fixture-session"
                    }},
                   2_000

    refute_receive {:acp, ^resumed, %{"type" => "item"}}
    assert :ok = ACP.prompt(resumed, "after resume")
    assert_receive {:acp, ^resumed, %{"kind" => "assistant", "id" => new_id}}, 1_000
    refute old_id == new_id
  end

  test "malformed and oversized output and child exit emit typed interruption" do
    for {command, error} <- [
          {"malformed", "invalid_frame"},
          {"oversized", "frame_too_large"},
          {"exit", "cli_exited"}
        ] do
      pid = new_session()
      ref = Process.monitor(pid)
      assert :ok = ACP.prompt(pid, command)
      assert_receive {:acp, ^pid, %{"type" => "error", "error" => ^error}}, 2_000
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
    end
  end

  test "a stalled host gets an explicit interruption after the delivery bound" do
    pid = new_session()
    assert :ok = ACP.prompt(pid, "flood")
    assert_receive {:acp, ^pid, %{"type" => "error", "error" => reason}}, 2_000
    assert reason in ["consumer_overrun", "input_overrun"]
    refute_receive {:acp, ^pid, %{"type" => "turn_end"}}
  end
end
