defmodule Samgita.Proxies.Proxy do
  use Samgita.Schema

  schema "outbound_proxies" do
    field :name, :string
    field :scheme, Ecto.Enum, values: [:http, :https], default: :http
    field :host, :string
    field :port, :integer
    timestamps()
  end
end

defmodule Samgita.Proxies.Binding do
  use Ecto.Schema

  @primary_key {:service, :string, autogenerate: false}
  schema "outbound_proxy_bindings" do
    field :proxy_id, :binary_id
  end
end

defmodule Samgita.Proxies do
  @moduledoc """
  Named outbound proxies. The GitHub console's route exists independently of
  its PAT so that the first connection can use the selected proxy.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Samgita.Proxies.{Binding, Proxy}
  alias Samgita.Repo

  @github "github_pat"

  def list_proxies, do: Repo.all(from p in Proxy, order_by: p.name)

  def change_proxy(%Proxy{} = proxy, attrs \\ %{}) do
    proxy
    |> cast(attrs, [:name, :scheme, :host, :port])
    |> update_change(:name, &trim/1)
    |> update_change(:host, &trim/1)
    |> validate_required([:name, :scheme, :host, :port])
    |> validate_length(:name, max: 100)
    |> validate_length(:host, max: 253)
    |> validate_change(:host, fn :host, host ->
      if valid_host?(host), do: [], else: [host: "enter a hostname or IP address without a port"]
    end)
    |> validate_number(:port, greater_than: 0, less_than_or_equal_to: 65_535)
    |> unique_constraint(:name)
  end

  defp trim(nil), do: nil
  defp trim(value), do: String.trim(value)

  defp valid_host?(host) do
    if String.contains?(host, ":") or Regex.match?(~r/\A[0-9.]+\z/, host) do
      match?({:ok, _}, :inet.parse_strict_address(String.to_charlist(host)))
    else
      host
      |> String.split(".")
      |> Enum.all?(&Regex.match?(~r/\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\z/, &1))
    end
  end

  def save_proxy(%Proxy{} = proxy, attrs) do
    proxy
    |> change_proxy(attrs)
    |> Repo.insert_or_update(stale_error_field: :name, stale_error_message: "no longer exists")
  end

  def delete_proxy(%Proxy{} = proxy) do
    changeset =
      proxy
      |> change()
      |> foreign_key_constraint(:id, name: :outbound_proxy_bindings_proxy_id_fkey)

    case Repo.delete(changeset, stale_error_field: :name) do
      {:ok, proxy} -> {:ok, proxy}
      {:error, %{errors: [id: _]}} -> {:error, :in_use}
      {:error, %{errors: [name: _]}} -> {:error, :not_found}
    end
  end

  def github_proxy do
    Repo.one(
      from p in Proxy,
        join: b in Binding,
        on: b.proxy_id == p.id,
        where: b.service == @github
    )
  end

  def set_github_proxy(nil) do
    Repo.delete_all(from b in Binding, where: b.service == @github)
    :ok
  end

  def set_github_proxy(id) do
    changeset =
      %Binding{service: @github}
      |> cast(%{proxy_id: id}, [:proxy_id])
      |> validate_required([:proxy_id])
      |> foreign_key_constraint(:proxy_id)

    case Repo.insert(changeset, on_conflict: {:replace, [:proxy_id]}, conflict_target: :service) do
      {:ok, _} -> :ok
      {:error, _} -> {:error, :not_found}
    end
  end
end
