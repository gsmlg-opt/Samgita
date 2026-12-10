defmodule SamgitaCliHost.Profiles do
  @moduledoc "Fixed ACP entrypoints selected by an operator on the workspace host."

  def command(profile, executable, opts \\ []) do
    with true <- is_binary(executable) and Path.type(executable) == :absolute,
         {:ok, args} <- arguments(profile, opts) do
      {:ok, {executable, args}}
    else
      false -> {:error, :invalid_executable}
      error -> error
    end
  end

  defp arguments("claude-code", _opts), do: {:ok, []}

  defp arguments("grok-build", opts) do
    case Keyword.get(opts, :grok_entrypoint, "agent stdio") do
      "agent stdio" -> {:ok, ["agent", "stdio"]}
      "acp" -> {:ok, ["acp"]}
      _ -> {:error, :invalid_grok_entrypoint}
    end
  end

  defp arguments("antigravity", opts) do
    if Keyword.get(opts, :mcp_servers, []) == [],
      do: {:ok, ["acp"]},
      else: {:ok, ["acp", "--process-per-session"]}
  end

  defp arguments(_, _), do: {:error, :unknown_profile}
end
