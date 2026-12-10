defmodule SamgitaProtocol.CLISessions do
  @moduledoc """
  Optional private-host JSON Lines binding for interactive CLI sessions. Each
  call selects the versioned capability and correlates its response. A host
  snapshot describes the individual operations the current session supports.
  """
  @capability "cli_sessions.v1"
  def capability, do: @capability

  def request(method, params, id) do
    %{"v" => 1, "capability" => @capability, "id" => id, "method" => method, "params" => params}
  end

  def response(%{"v" => 1, "capability" => @capability, "id" => id} = reply, id) do
    case reply do
      %{"error" => %{"code" => code}} when is_binary(code) -> {:error, code}
      %{"result" => result} when is_map(result) -> {:ok, result}
      _ -> {:error, :invalid_host_response}
    end
  end

  def response(_, _), do: {:error, :invalid_host_response}
end
