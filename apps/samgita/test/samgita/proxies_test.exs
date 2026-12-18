defmodule Samgita.ProxiesTest do
  use Samgita.DataCase, async: true
  alias Samgita.GitHub.HTTP
  alias Samgita.Proxies
  alias Samgita.Proxies.Proxy

  test "the console selects one saved proxy independently of the GitHub account" do
    assert is_nil(Proxies.github_proxy())
    first = proxy("Office", 8080)
    second = proxy("Home", 3128)
    assert :ok = Proxies.set_github_proxy(first.id)
    assert :ok = Proxies.set_github_proxy(second.id)
    assert {:ok, edited} = Proxies.save_proxy(second, %{host: "proxy.example", scheme: :https})
    assert Proxies.github_proxy() == edited
    assert {:error, :in_use} = Proxies.delete_proxy(edited)
    assert {:ok, _} = Proxies.delete_proxy(first)
    assert {:error, :not_found} = Proxies.set_github_proxy(first.id)
    assert Proxies.github_proxy() == edited
    assert :ok = Proxies.set_github_proxy(nil)
    assert {:ok, _} = Proxies.delete_proxy(edited)
    assert is_nil(Proxies.github_proxy())
  end

  test "an edited proxy needs a host and a distinct name" do
    proxy("First", 8080)
    second = proxy("Second", 8081)
    assert {:error, blank} = Proxies.save_proxy(second, %{host: ""})
    assert errors_on(blank).host == ["can't be blank"]
    assert {:error, duplicate} = Proxies.save_proxy(second, %{name: " First "})
    assert errors_on(duplicate).name == ["has already been taken"]
  end

  test "the next console request uses the selected proxy, then goes direct after clearing it" do
    {origin, origin_port} = listener()
    {forwarder, proxy_port} = listener()
    proxy = proxy("Loopback", proxy_port)
    base = "http://127.0.0.1:#{origin_port}"
    destination = %{HTTP.pat_destination() | api_url: base, uri: URI.parse(base)}
    url = base <> "/facts"

    assert :ok = Proxies.set_github_proxy(proxy.id)
    proxied = reply_once(forwarder, "proxied")
    assert {:ok, %{body: "proxied"}} = HTTP.request(:get, url, [], nil, destination: destination)
    assert Task.await(proxied) == "GET #{url} HTTP/1.1\r\n"

    assert :ok = Proxies.set_github_proxy(nil)
    direct = reply_once(origin, "direct")
    assert {:ok, %{body: "direct"}} = HTTP.request(:get, url, [], nil, destination: destination)
    assert Task.await(direct) == "GET /facts HTTP/1.1\r\n"
  end

  test "a refused HTTPS tunnel fails without opening a direct connection" do
    {origin, origin_port} = listener()
    {forwarder, proxy_port} = listener()
    proxy = proxy("Loopback", proxy_port)
    base = "https://127.0.0.1:#{origin_port}"
    destination = %{HTTP.pat_destination() | api_url: base, uri: URI.parse(base)}

    assert :ok = Proxies.set_github_proxy(proxy.id)
    tunnel = reply_once(forwarder, "", "502 Bad Gateway")

    assert {:error, :transport_unavailable} =
             HTTP.request(:get, base <> "/facts", [], nil, destination: destination)

    assert Task.await(tunnel) == "CONNECT 127.0.0.1:#{origin_port} HTTP/1.1\r\n"
    assert {:error, :timeout} = :gen_tcp.accept(origin, 0)
  end

  defp proxy(name, port) do
    {:ok, proxy} =
      Proxies.save_proxy(%Proxy{}, %{name: name, host: "127.0.0.1", port: port, scheme: :http})

    proxy
  end

  defp listener do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, active: false, packet: :line, ip: {127, 0, 0, 1}])

    on_exit(fn -> :gen_tcp.close(listener) end)
    {:ok, port} = :inet.port(listener)
    {listener, port}
  end

  defp reply_once(listener, body, status \\ "200 OK") do
    Task.async(fn ->
      {:ok, socket} = :gen_tcp.accept(listener, 5_000)
      {:ok, line} = :gen_tcp.recv(socket, 0, 5_000)
      read_headers(socket)

      :ok =
        :gen_tcp.send(
          socket,
          "HTTP/1.1 #{status}\r\nContent-Length: #{byte_size(body)}\r\n\r\n#{body}"
        )

      :gen_tcp.close(socket)
      line
    end)
  end

  defp read_headers(socket) do
    case :gen_tcp.recv(socket, 0, 5_000) do
      {:ok, "\r\n"} -> :ok
      {:ok, _} -> read_headers(socket)
    end
  end
end
