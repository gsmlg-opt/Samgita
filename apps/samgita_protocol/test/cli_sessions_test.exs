defmodule SamgitaProtocol.CLISessionsTest do
  use ExUnit.Case, async: true
  alias SamgitaProtocol.CLISessions

  test "platform and host correlate their private socket handshake" do
    path = Application.app_dir(:samgita_protocol, "priv/cli_sessions/v1")
    request = JSON.decode!(File.read!(Path.join(path, "probe.request.json")))
    reply = JSON.decode!(File.read!(Path.join(path, "probe.response.json")))
    assert CLISessions.request("probe", request["params"], "probe-1") == request
    assert {:ok, %{"protocol_version" => 1}} = CLISessions.response(reply, request["id"])
    assert {:error, :invalid_host_response} = CLISessions.response(reply, "probe-2")
  end
end
