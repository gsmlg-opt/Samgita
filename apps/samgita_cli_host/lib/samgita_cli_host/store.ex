defmodule SamgitaCliHost.Store do
  @moduledoc false

  # Names are restricted at the RPC boundary. The daemon exclusively owns this directory.
  def read(dir, name) do
    case File.read(Path.join(dir, name)) do
      {:ok, json} ->
        case JSON.decode(json) do
          {:ok, map} when is_map(map) -> {:ok, map}
          _ -> {:error, :unreadable_journal}
        end

      {:error, :enoent} ->
        :missing

      _ ->
        {:error, :unreadable_journal}
    end
  end

  def write!(dir, name, value) do
    path = Path.join(dir, name)
    tmp = path <> "." <> Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)

    try do
      File.open!(tmp, [:exclusive, :write, :binary], fn file ->
        :ok = IO.binwrite(file, JSON.encode_to_iodata!(value))
        :ok = :file.sync(file)
      end)

      File.rename!(tmp, path)
      {:ok, parent} = :file.open(String.to_charlist(dir), [:raw, :read, :directory])

      try do
        :ok = :file.sync(parent)
      after
        :file.close(parent)
      end
    after
      File.rm(tmp)
    end
  end
end
