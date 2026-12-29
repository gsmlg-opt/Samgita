import Config

config :samgita,
       :cli_providers_enabled,
       System.get_env("SAMGITA_CLI_PROVIDERS_ENABLED", "true") == "true"

secrethub_refs =
  if json = System.get_env("SAMGITA_SECRETHUB_REFS") do
    with {:ok, scopes} when is_map(scopes) and map_size(scopes) > 0 <- Jason.decode(json),
         true <-
           Enum.all?(scopes, fn {scope, refs} ->
             scope in ~w(api_keys agent_credentials github_secrets event_credentials codex_host_secrets) and
               is_map(refs) and map_size(refs) in 1..128 and
               Enum.all?(refs, fn
                 {name, %{"path" => path, "field" => field} = ref} ->
                   name != "" and
                     (scope != "agent_credentials" or match?({:ok, ^name}, Ecto.UUID.cast(name))) and
                     is_binary(path) and path != "" and is_binary(field) and
                     field != "" and
                     Enum.all?(Map.keys(ref), &(&1 in ~w(path field version))) and
                     (not Map.has_key?(ref, "version") or
                        (is_integer(ref["version"]) and ref["version"] > 0))

                 _ ->
                   false
               end)
           end) do
      scopes
    else
      _ -> raise "SAMGITA_SECRETHUB_REFS requires nonempty scoped SecretHub references"
    end
  else
    %{}
  end

config :samgita, :secrethub_refs, secrethub_refs

api_keys =
  System.get_env("SAMGITA_API_KEYS", "")
  |> String.split(",", trim: true)
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))

config :samgita, :api_keys, api_keys

# Reuse the platform's external runtime-reference pattern; values never enter Repo.
if encoded = System.get_env("SAMGITA_GITHUB_SECRETS") do
  with {:ok, values} when is_map(values) <- Jason.decode(encoded),
       true <-
         Enum.all?(values, fn {reference, value} ->
           is_binary(reference) && byte_size(reference) in 1..200 && is_binary(value) &&
             byte_size(value) in 1..65_536
         end) do
    config :samgita, :github_secrets, values
  else
    _ -> raise "SAMGITA_GITHUB_SECRETS must map versioned references to secret values"
  end
end

# Codex host credential references (design §11): {"reference": "token", ...}.
if encoded = System.get_env("SAMGITA_CODEX_HOST_SECRETS") do
  with {:ok, values} when is_map(values) <- Jason.decode(encoded),
       true <-
         Enum.all?(values, fn {reference, value} ->
           is_binary(reference) && byte_size(reference) in 1..200 && is_binary(value) &&
             byte_size(value) in 1..8192
         end) do
    config :samgita, :codex_host_secrets, values
  else
    _ -> raise "SAMGITA_CODEX_HOST_SECRETS must map reference names to secret values"
  end
end

# Only custom GitHub App hosts need an operator-supplied destination.
if encoded = System.get_env("SAMGITA_GITHUB_HOSTS") do
  with {:ok, values} when is_map(values) <- Jason.decode(encoded) do
    hosts =
      Map.new(Map.delete(values, "github.com"), fn {host, value} ->
        with %{"api_url" => api_url, "addresses" => addresses} <- value,
             true <- is_binary(api_url) && is_list(addresses) && addresses != [] do
          pins =
            Enum.map(addresses, fn address ->
              with true <- is_binary(address),
                   {:ok, pin} <- :inet.parse_address(String.to_charlist(address)) do
                pin
              else
                _ -> raise "SAMGITA_GITHUB_HOSTS requires explicit IP addresses"
              end
            end)

          {host,
           %{api_url: api_url, addresses: pins, allow_insecure: value["allow_insecure"] == true}}
        else
          _ -> raise "SAMGITA_GITHUB_HOSTS requires exact API bases and approved IP addresses"
        end
      end)

    config :samgita, :github_hosts, hosts
  else
    _ -> raise "SAMGITA_GITHUB_HOSTS must be a JSON object"
  end
end

if encoded_destinations = System.get_env("SAMGITA_EVENT_DESTINATIONS") do
  with {:ok, values} when is_map(values) <- Jason.decode(encoded_destinations) do
    destinations =
      Map.new(values, fn {agent_id, value} ->
        with %{"url" => url, "addresses" => addresses} <- value,
             true <- is_binary(url) && is_list(addresses) && addresses != [] do
          pins =
            Enum.map(addresses, fn address ->
              with true <- is_binary(address),
                   {:ok, pin} <- :inet.parse_address(String.to_charlist(address)) do
                pin
              else
                _ -> raise "SAMGITA_EVENT_DESTINATIONS requires explicit IP addresses"
              end
            end)

          {agent_id,
           %{url: url, addresses: pins, allow_insecure: value["allow_insecure"] == true}}
        else
          _ -> raise "SAMGITA_EVENT_DESTINATIONS requires Agent IDs, exact URLs and IP addresses"
        end
      end)

    config :samgita, :event_destinations, destinations
  else
    _ -> raise "SAMGITA_EVENT_DESTINATIONS must be a JSON object"
  end
end

if encoded_credentials = System.get_env("SAMGITA_EVENT_CREDENTIALS") do
  with {:ok, values} when is_map(values) <- Jason.decode(encoded_credentials),
       true <-
         Enum.all?(values, fn {reference, token} ->
           is_binary(reference) && is_binary(token) && byte_size(token) in 1..8192 &&
             !String.contains?(token, ["\r", "\n"])
         end) do
    config :samgita, :event_credentials, values
  else
    _ -> raise "SAMGITA_EVENT_CREDENTIALS must map references to service credentials"
  end
end

if encoded_keys = System.get_env("SAMGITA_LEASE_KEYS") do
  with {:ok, values} when is_map(values) <- Jason.decode(encoded_keys),
       true <- map_size(values) > 0 do
    keys =
      Map.new(values, fn {id, encoded} ->
        with true <- is_binary(id) && Regex.match?(~r/\A[A-Za-z0-9_-]{1,100}\z/, id),
             true <- is_binary(encoded),
             {:ok, key} <- Base.decode64(encoded),
             true <- byte_size(key) >= 32 do
          {id, key}
        else
          _ -> raise "SAMGITA_LEASE_KEYS must contain named base64 keys of at least 32 bytes"
        end
      end)

    active = System.get_env("SAMGITA_LEASE_KEY_ID")
    if !Map.has_key?(keys, active), do: raise("SAMGITA_LEASE_KEY_ID must name a configured key")
    config :samgita, :lease_keys, keys
    config :samgita, :lease_key_id, active
  else
    _ -> raise "SAMGITA_LEASE_KEYS must be a nonempty JSON object"
  end
end

if encoded_keys = System.get_env("SAMGITA_NATIVE_PAYLOAD_KEYS") do
  with {:ok, values} when is_map(values) and map_size(values) > 0 <- Jason.decode(encoded_keys) do
    keys =
      Map.new(values, fn {id, encoded} ->
        with true <- is_binary(id) && Regex.match?(~r/\A[A-Za-z0-9_-]{1,100}\z/, id),
             true <- is_binary(encoded),
             {:ok, key} <- Base.decode64(encoded),
             true <- byte_size(key) == 32 do
          {id, key}
        else
          _ -> raise "SAMGITA_NATIVE_PAYLOAD_KEYS requires named base64 keys of exactly 32 bytes"
        end
      end)

    active = System.get_env("SAMGITA_NATIVE_PAYLOAD_KEY_ID")

    unless Map.has_key?(keys, active),
      do: raise("SAMGITA_NATIVE_PAYLOAD_KEY_ID must name a configured key")

    config :samgita, :native_payload_keys, keys
    config :samgita, :native_payload_key_id, active
  else
    _ -> raise "SAMGITA_NATIVE_PAYLOAD_KEYS must be a nonempty JSON object"
  end
end

if port = System.get_env("PORT") do
  config :samgita_web, SamgitaWeb.Endpoint, http: [port: String.to_integer(port)]
end

if config_env() == :prod do
  database_url = System.get_env("DATABASE_URL") || raise "DATABASE_URL is required"
  secret_key_base = System.get_env("SECRET_KEY_BASE") || raise "SECRET_KEY_BASE is required"

  if api_keys == [] and not Map.has_key?(secrethub_refs, "api_keys"),
    do: raise("Configure api_keys in SAMGITA_SECRETHUB_REFS or supply SAMGITA_API_KEYS")

  config :samgita, Samgita.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE", "10")),
    socket_options: if(System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: [])

  host = System.get_env("PHX_HOST", "localhost")

  config :samgita_web, SamgitaWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}, port: String.to_integer(System.get_env("PORT", "4870"))],
    secret_key_base: secret_key_base
end

if json = System.get_env("SAMGITA_ISSUE_PILOTS") do
  case Jason.decode(json) do
    {:ok, mappings} when is_map(mappings) ->
      config :samgita, :issue_pilots, mappings

    _ ->
      raise "SAMGITA_ISSUE_PILOTS requires a JSON object keyed by mapping ID"
  end
end
