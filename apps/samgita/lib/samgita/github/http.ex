defmodule Samgita.GitHub.HTTP do
  @moduledoc """
  Bounded, nonredirecting HTTP. GitHub.com uses its fixed HTTPS API origin.
  Only the PAT console uses the operator's selected proxy, resolved when sending
  each request. Only custom GitHub App hosts use `:github_hosts`
  with approved addresses and an API base that may include `/api/v3`.
  Plain HTTP requires `allow_insecure: true` and exclusively loopback addresses.
  The original hostname remains the HTTP Host and TLS SNI/verification name.
  """
  alias Samgita.GitHub.Failure
  @api_url "https://api.github.com"
  @github_com %{api_url: @api_url, uri: URI.parse(@api_url), address: nil}
  @max_bytes 2_097_152
  @connect_timeout 10_000
  @timeout 20_000
  @cleanup_timeout 1_000

  @doc false
  def request_timeout, do: @timeout

  def github_com, do: @github_com

  def pat_destination, do: Map.put(@github_com, :proxy_scope, :github_pat)

  def resolve("github.com"), do: {:ok, github_com()}

  def resolve(host) when is_binary(host) do
    with %{api_url: base, addresses: approved} = approval <-
           Application.get_env(:samgita, :github_hosts, %{})[host],
         true <- is_list(approved) && approved != [] && Enum.all?(approved, &valid_ip?/1),
         {:ok, uri} <- base_uri(base),
         {:ok, addresses} <- addresses(uri.host),
         true <- Enum.all?(addresses, &(&1 in approved)),
         true <-
           uri.scheme == "https" ||
             (approval[:allow_insecure] == true && Enum.all?(addresses, &loopback?/1)) do
      {:ok, %{api_url: String.trim_trailing(base, "/"), address: hd(addresses), uri: uri}}
    else
      {:error, %Failure{}} = error -> error
      _ -> {:error, Failure.new(:permanent, :unapproved_destination)}
    end
  rescue
    _ -> {:error, Failure.new(:permanent, :unapproved_destination)}
  end

  def resolve(_), do: {:error, Failure.new(:permanent, :unapproved_destination)}

  @doc "The injectable transport contract; opts contain an already resolved :destination."
  def request(method, url, headers, body, opts) do
    safe_request(method, url, headers, body, opts)
  end

  @doc false
  def pat_action(action, repository, number, headers, body, opts) do
    destination = Keyword.fetch!(opts, :destination)

    with true <- is_integer(number) && number > 0,
         true <- safe_repository?(repository),
         {:ok, method, suffix} <- action_endpoint(action, number),
         {:ok, payload} <- Jason.decode(body),
         true <- action_payload?(action, payload),
         url = destination.api_url <> "/repos/#{repository.owner}/#{repository.name}" <> suffix,
         true <- approved_url?(URI.parse(url), destination) do
      fetch(method, url, headers, body, destination)
    else
      _ -> {:error, :transport_unavailable}
    end
  rescue
    _ -> {:error, :transport_unavailable}
  catch
    _, _ -> {:error, :transport_unavailable}
  end

  defp action_endpoint(action, number) when action in [:close_issue, :reopen_issue],
    do: {:ok, :patch, "/issues/#{number}"}

  defp action_endpoint(:close_pull, number), do: {:ok, :patch, "/pulls/#{number}"}
  defp action_endpoint(:approve_pull, number), do: {:ok, :post, "/pulls/#{number}/reviews"}

  defp action_endpoint(action, number) when action in [:merge_pull, :rebase_pull],
    do: {:ok, :put, "/pulls/#{number}/merge"}

  defp action_endpoint(_, _), do: :error

  defp action_payload?(action, %{"state" => "closed"} = body)
       when action in [:close_issue, :close_pull],
       do: map_size(body) == 1

  defp action_payload?(:reopen_issue, %{"state" => "open"} = body), do: map_size(body) == 1

  defp action_payload?(:approve_pull, %{"event" => "APPROVE", "commit_id" => sha} = body),
    do: map_size(body) == 2 && safe_sha?(sha)

  defp action_payload?(action, %{"sha" => sha, "merge_method" => method} = body)
       when action in [:merge_pull, :rebase_pull],
       do:
         map_size(body) == 2 && safe_sha?(sha) &&
           method == if(action == :merge_pull, do: "merge", else: "rebase")

  defp action_payload?(_, _), do: false

  defp safe_sha?(sha),
    do: is_binary(sha) && Regex.match?(~r/\A[0-9a-fA-F]{40}(?:[0-9a-fA-F]{24})?\z/, sha)

  defp safe_repository?(%{owner: owner, name: name}) when is_binary(owner) and is_binary(name),
    do:
      Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,99}\z/, owner) &&
        Regex.match?(~r/\A[A-Za-z0-9_.-]{1,100}\z/, name) && name not in [".", ".."]

  defp safe_repository?(_), do: false

  defp safe_request(method, url, headers, body, opts) do
    destination = Keyword.fetch!(opts, :destination)
    uri = URI.parse(url)

    with true <- read_only_method?(method, uri, destination),
         true <- approved_url?(uri, destination) do
      fetch(method, url, headers, body, destination)
    else
      _ -> {:error, :transport_unavailable}
    end
  rescue
    _ -> {:error, :transport_unavailable}
  catch
    _, _ -> {:error, :transport_unavailable}
  end

  defp proxy_for(%{proxy_scope: :github_pat}) do
    case Samgita.Proxies.github_proxy() do
      nil -> nil
      proxy -> {proxy.scheme, proxy.host, proxy.port, [timeout: @connect_timeout]}
    end
  end

  defp proxy_for(_destination), do: nil

  defp fetch(method, url, headers, body, destination) do
    proxy = proxy_for(destination)

    # Reserve the final second for the request's explicit cleanup barrier. Killing
    # a caller task alone does not establish that Fetch's socket owner has stopped.
    deadline = System.monotonic_time(:millisecond) + @timeout - @cleanup_timeout

    promise =
      HTTP.fetch(url,
        method: method,
        headers: headers,
        body: body,
        proxy: proxy,
        connect_address: destination.address,
        connect_timeout: @connect_timeout,
        timeout: remaining(deadline),
        http_version: :http1,
        http1_reuse: false,
        redirect: :manual,
        decode_body: false,
        stream_response: true,
        response_header_limits: [max_head_bytes: 32_768],
        telemetry: false
      )

    completion = HTTP.Promise.completion(promise)

    result =
      try do
        case HTTP.Promise.await(promise, remaining(deadline)) do
          %HTTP.Response{} = response -> receive_response(response, deadline)
          {:error, _} -> {:error, :transport_unavailable}
        end
      rescue
        _ -> {:error, :transport_unavailable}
      catch
        :exit, _ -> {:error, :timeout}
      end

    case HTTP.RequestCompletion.abort_and_await(completion, @cleanup_timeout) do
      :ok -> result
      {:error, _} -> {:error, :transport_cleanup_unconfirmed}
    end
  end

  defp receive_response(response, deadline) do
    with {:ok, body} <- receive_body(response, deadline) do
      {:ok, %{status: response.status, headers: response.headers.headers, body: body}}
    end
  end

  defp receive_body(response, deadline) do
    case HTTP.Response.stream_pid(response) do
      stream when is_pid(stream) ->
        monitor = Process.monitor(stream)

        try do
          send(stream, {:read_chunk, self(), :ack})
          collect_body(stream, monitor, deadline, [], 0)
        after
          Process.demonitor(monitor, [:flush])
        end

      nil ->
        body = response.body || ""
        if byte_size(body) <= @max_bytes, do: {:ok, body}, else: {:error, :response_too_large}
    end
  end

  defp collect_body(stream, monitor, deadline, chunks, size) do
    receive do
      {:stream_chunk, ^stream, chunk, ack} ->
        if size + byte_size(chunk) <= @max_bytes do
          send(stream, {:stream_chunk_ack, ack})
          collect_body(stream, monitor, deadline, [chunk | chunks], size + byte_size(chunk))
        else
          {:error, :response_too_large}
        end

      {:stream_end, ^stream} ->
        {:ok, chunks |> Enum.reverse() |> IO.iodata_to_binary()}

      {:stream_trailers, ^stream, _headers} ->
        collect_body(stream, monitor, deadline, chunks, size)

      {:stream_error, ^stream, _reason} ->
        {:error, :transport_unavailable}

      {:DOWN, ^monitor, :process, ^stream, _reason} ->
        {:error, :transport_unavailable}
    after
      remaining(deadline) -> {:error, :timeout}
    end
  end

  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  defp approved_url?(uri, %{uri: base}) do
    uri.scheme == base.scheme && uri.host == base.host && uri.port == base.port &&
      is_nil(uri.userinfo) && is_nil(uri.fragment) && is_binary(uri.path) &&
      String.starts_with?(uri.path, String.trim_trailing(base.path || "", "/") <> "/")
  end

  defp read_only_method?(:get, _, _), do: true

  defp read_only_method?(:post, uri, %{uri: base}) do
    prefix = String.trim_trailing(base.path || "", "/")
    path = String.replace_prefix(uri.path || "", prefix, "")

    is_nil(uri.query) &&
      Regex.match?(~r/\A\/app\/installations\/[1-9][0-9]*\/access_tokens\z/, path)
  end

  defp read_only_method?(_, _, _), do: false

  defp base_uri(base) when is_binary(base) do
    uri = URI.parse(base)

    if uri.scheme in ["http", "https"] && is_binary(uri.host) && uri.host != "" &&
         safe_base_location?(uri),
       do: {:ok, uri},
       else: {:error, Failure.new(:permanent, :unapproved_destination)}
  end

  defp base_uri(_), do: {:error, Failure.new(:permanent, :unapproved_destination)}

  defp safe_base_location?(uri) do
    is_integer(uri.port) && uri.port in 1..65_535 && is_nil(uri.userinfo) &&
      is_nil(uri.query) && is_nil(uri.fragment) &&
      uri.path in [nil, "", "/", "/api/v3", "/api/v3/"]
  end

  defp addresses(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, address} -> {:ok, [address]}
      _ -> dns_addresses(host)
    end
  end

  defp dns_addresses(host) do
    results =
      for family <- [:inet, :inet6], do: :inet.getaddrs(String.to_charlist(host), family, 1_000)

    # A failed family must not hide an unapproved address behind a resolver failure.
    if Enum.all?(results, &(match?({:ok, _}, &1) or &1 == {:error, :nxdomain})) do
      resolved_addresses(results)
    else
      {:error, Failure.new(:retryable, :dns_unavailable)}
    end
  end

  defp resolved_addresses(results) do
    case results |> Enum.flat_map(&address_values/1) |> Enum.uniq() |> Enum.sort() do
      [] -> {:error, Failure.new(:retryable, :dns_unavailable)}
      values -> {:ok, values}
    end
  end

  defp address_values({:ok, values}), do: values
  defp address_values(_), do: []

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_), do: false

  defp valid_ip?(ip) when is_tuple(ip) and tuple_size(ip) == 4,
    do: ip |> Tuple.to_list() |> Enum.all?(&(is_integer(&1) && &1 in 0..255))

  defp valid_ip?(ip) when is_tuple(ip) and tuple_size(ip) == 8,
    do: ip |> Tuple.to_list() |> Enum.all?(&(is_integer(&1) && &1 in 0..65_535))

  defp valid_ip?(_), do: false
end
