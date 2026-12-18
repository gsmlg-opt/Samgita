defmodule Samgita.Repo.Migrations.AddOutboundProxies do
  use Ecto.Migration

  def change do
    create table(:outbound_proxies, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :name, :text, null: false
      add :scheme, :text, null: false
      add :host, :text, null: false
      add :port, :integer, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:outbound_proxies, [:name])

    create table(:outbound_proxy_bindings, primary_key: false) do
      add :service, :text, primary_key: true
      add :proxy_id, references(:outbound_proxies, type: :uuid, on_delete: :restrict), null: false
    end
  end
end
