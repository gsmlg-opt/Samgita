defmodule Samgita.Credentials do
  @moduledoc """
  Resolves operator-configured aliases through the local SecretHub Agent.
  A managed scope replaces its entire legacy map. Aliases from database rows
  never select arbitrary SDK paths, and unavailable references never fall back.
  """
  def managed_scopes do
    for {name, refs} <- Application.get_env(:samgita, :secrethub_refs, %{}),
        into: %{},
        do: {name, map_size(refs)}
  end

  def managed_agent?(id), do: Map.has_key?(agent_refs(), id)

  defp agent_refs,
    do: Map.get(Application.get_env(:samgita, :secrethub_refs, %{}), "agent_credentials", %{})

  def agent_secret(id) do
    with {:ok, value} when byte_size(value) in 32..4096 <- read(agent_refs()[id]),
         false <- String.contains?(value, ["\r", "\n", <<0>>]) do
      {:ok, value}
    else
      _ -> :unavailable
    end
  end

  def current_agent?(%{agent_id: id, reference: reference, digest: digest}) do
    if managed_agent?(id) or reference == "secrethub:" <> id do
      case agent_secret(id) do
        {:ok, value} -> :crypto.hash_equals(:crypto.hash(:sha256, value), digest)
        _ -> false
      end
    else
      true
    end
  end

  def api_keys do
    case configured("api_keys") do
      :legacy ->
        {:ok, Application.get_env(:samgita, :api_keys, [])}

      refs when is_map(refs) and map_size(refs) > 0 ->
        Enum.reduce_while(refs, {:ok, []}, fn {_, ref}, {:ok, keys} ->
          case read(ref) do
            {:ok, key} when byte_size(key) <= 8192 -> {:cont, {:ok, [key | keys]}}
            _ -> {:halt, :unavailable}
          end
        end)

      _ ->
        :unavailable
    end
  end

  def resolve(scope, name)
      when scope in [:github_secrets, :event_credentials, :codex_host_secrets] do
    case configured(Atom.to_string(scope)) do
      :legacy ->
        Map.get(Application.get_env(:samgita, scope, %{}), name)

      refs when is_map(refs) ->
        case read(refs[name]) do
          {:ok, value} -> value
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp configured(scope) do
    Map.get(Application.get_env(:samgita, :secrethub_refs, %{}), scope, :legacy)
  end

  defp read(%{"path" => path, "field" => field} = ref)
       when is_binary(path) and is_binary(field) do
    with {:ok, %{data: %{^field => value}, version: version}} <-
           SecretHub.SDK.get_secret(path, timeout: 2500),
         true <- !Map.has_key?(ref, "version") or ref["version"] == version,
         true <- is_binary(value) and byte_size(value) in 1..65_536 do
      {:ok, value}
    else
      _ -> :unavailable
    end
  rescue
    _ -> :unavailable
  catch
    :exit, _ -> :unavailable
  end

  defp read(_), do: :unavailable
end
