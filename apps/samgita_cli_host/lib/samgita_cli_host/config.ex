defmodule SamgitaCliHost.Config do
  @moduledoc "Trusted local host presets. Wire requests select preset IDs and checkout paths."
  alias SamgitaCliHost.Profiles

  def load!(path) do
    uid = System.cmd("id", ["-u"]) |> elem(0) |> String.trim() |> String.to_integer()
    %File.Stat{type: :regular, uid: file_uid, mode: mode} = File.stat!(path)
    true = file_uid in [0, uid] and Bitwise.band(mode, 0o022) == 0
    config = path |> File.read!() |> JSON.decode!()

    %{"state_dir" => state_dir, "socket" => socket, "instances" => instances, "roots" => roots} =
      config

    for dir <- [state_dir, Path.dirname(socket)] do
      true = Path.type(dir) == :absolute
      ensure_private!(dir)
    end

    Enum.each([state_dir, Path.dirname(socket)], fn dir ->
      %File.Stat{uid: ^uid} = File.stat!(dir)
    end)

    roots =
      Enum.map(roots, fn root ->
        {:ok, dir} = directory(root)
        dir
      end)

    instances =
      Map.new(instances, fn {id, preset} ->
        true = valid_id?(id)

        %{
          "profile" => profile,
          "executable" => binary,
          "account_version" => version,
          "config_dir" => home
        } = preset

        true = profile in ["antigravity", "claude-code", "grok-build"]
        true = is_binary(version) and byte_size(version) > 0
        true = Path.type(binary) == :absolute
        {:ok, home} = directory(home)
        protected = MapSet.new(~w(HOME XDG_CONFIG_HOME CLAUDE_CONFIG_DIR))
        credentials = preset |> Map.get("credential_env", %{}) |> Map.keys() |> MapSet.new()
        true = MapSet.disjoint?(protected, credentials)
        capacity = Map.get(preset, "max_sessions", 1)
        true = is_integer(capacity) and capacity > 0
        {id, Map.merge(preset, %{"config_dir" => home, "max_sessions" => capacity})}
      end)

    homes = Enum.map(instances, fn {_, p} -> p["config_dir"] end)
    true = length(homes) == MapSet.size(MapSet.new(homes))

    %{state_dir: state_dir, socket: socket, instances: instances, roots: roots}
  end

  defp ensure_private!(dir) do
    case File.mkdir(dir) do
      :ok -> File.chmod!(dir, 0o700)
      {:error, :eexist} -> :ok
    end

    %File.Stat{type: :directory, mode: mode} = File.lstat!(dir)
    true = Bitwise.band(mode, 0o077) == 0
  end

  def valid_id?(id),
    do: is_binary(id) and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,99}\z/, id)

  def preset(%{instances: instances}, id) do
    case Map.fetch(instances, id) do
      {:ok, %{"enabled" => false}} -> {:error, :instance_disabled}
      {:ok, preset} -> {:ok, preset}
      :error -> {:error, :unknown_instance}
    end
  end

  def directory(path) when is_binary(path) do
    with :absolute <- Path.type(path),
         false <- String.contains?(path, [<<0>>, "\n", "\r"]),
         {resolved, 0} <- System.cmd("realpath", [path], stderr_to_stdout: true),
         resolved = String.trim_trailing(resolved, "\n"),
         true <- File.dir?(resolved) do
      {:ok, resolved}
    else
      _ -> {:error, :invalid_directory}
    end
  end

  def directory(_), do: {:error, :invalid_directory}

  def workspace(config, path) do
    with {:ok, dir} <- directory(path),
         true <-
           Enum.any?(
             config.roots,
             &(dir == &1 or String.starts_with?(dir, String.trim_trailing(&1, "/") <> "/"))
           ) do
      {:ok, dir}
    else
      _ -> {:error, :invalid_workspace}
    end
  end

  def binding(config, %{
        "session_id" => sid,
        "instance_id" => iid,
        "workspace" => path,
        "account_version" => version,
        "profile" => profile
      }) do
    with true <- valid_id?(sid),
         {:ok, preset} <- preset(config, iid),
         true <- preset["account_version"] == version and preset["profile"] == profile,
         {:ok, cwd} <- workspace(config, path) do
      # Includes credential references and executable/configuration selection, never credential values.
      fingerprint =
        :crypto.hash(
          :sha256,
          :erlang.term_to_binary(Map.drop(preset, ["enabled", "max_sessions"]))
        )
        |> Base.encode16()

      {:ok,
       %{
         "session_id" => sid,
         "instance_id" => iid,
         "workspace" => cwd,
         "account_version" => version,
         "profile" => profile,
         "preset_hash" => fingerprint
       }, preset}
    else
      false -> {:error, :invalid_binding}
      error -> error
    end
  end

  def binding(_, _), do: {:error, :invalid_binding}

  def options(preset, cwd, mcp_ids) do
    with {:ok, mcp} <- mcp_servers(preset, mcp_ids),
         {:ok, {binary, args}} <-
           Profiles.command(preset["profile"], preset["executable"],
             grok_entrypoint: preset["grok_entrypoint"] || "agent stdio",
             mcp_servers: mcp
           ),
         {:ok, env} <- environment(preset) do
      {:ok,
       [
         profile: preset["profile"],
         executable: binary,
         args: args,
         cwd: cwd,
         env: env,
         mcp_servers: mcp
       ]}
    end
  end

  defp mcp_servers(preset, ids) when is_list(ids) do
    allowed = Map.get(preset, "mcp_servers", %{})

    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, servers} ->
      case Map.fetch(allowed, id) do
        {:ok, %{"type" => "http", "url" => url} = descriptor} when is_binary(url) ->
          case resolve_headers(Map.get(descriptor, "headers", [])) do
            {:ok, headers} ->
              mcp = %{"type" => "http", "name" => id, "url" => url, "headers" => headers}
              {:cont, {:ok, servers ++ [mcp]}}

            error ->
              {:halt, error}
          end

        _ ->
          {:halt, {:error, :invalid_mcp_server}}
      end
    end)
  end

  defp mcp_servers(_, _), do: {:error, :invalid_mcp_server}

  # HTTP credentials, like CLI credentials, are resolved only on the host.
  defp resolve_headers(headers) when is_list(headers) do
    Enum.reduce_while(headers, {:ok, []}, fn
      %{"name" => name, "value_env" => ref}, {:ok, acc} when is_binary(name) and is_binary(ref) ->
        case System.fetch_env(ref) do
          {:ok, value} -> {:cont, {:ok, acc ++ [%{"name" => name, "value" => value}]}}
          :error -> {:halt, {:error, :missing_credential_reference}}
        end

      _, _ ->
        {:halt, {:error, :invalid_mcp_header}}
    end)
  end

  defp resolve_headers(_), do: {:error, :invalid_mcp_header}

  defp environment(preset) do
    home = preset["config_dir"]

    base =
      preset
      |> Map.get("environment", %{})
      |> Map.merge(%{
        "HOME" => home,
        "XDG_CONFIG_HOME" => Path.join(home, ".config"),
        "CLAUDE_CONFIG_DIR" => Path.join(home, ".claude")
      })

    Enum.reduce_while(Map.get(preset, "credential_env", %{}), {:ok, base}, fn {key, ref},
                                                                              {:ok, env} ->
      case System.fetch_env(ref) do
        {:ok, value} -> {:cont, {:ok, Map.put(env, key, value)}}
        :error -> {:halt, {:error, :missing_credential_reference}}
      end
    end)
  end
end
