defmodule SamgitaCliHost.Capacity do
  @moduledoc false
  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  def claim(instance, max), do: GenServer.call(__MODULE__, {:claim, instance, max})
  def release, do: GenServer.cast(__MODULE__, {:release, self()})

  @impl true
  def init(slots), do: {:ok, slots}
  @impl true
  def handle_call({:claim, instance, max}, {pid, _}, slots) do
    cond do
      Map.has_key?(slots, pid) ->
        {:reply, :ok, slots}

      Enum.count(slots, fn {_, {id, _}} -> id == instance end) >= max ->
        {:reply, {:error, :instance_at_capacity}, slots}

      true ->
        {:reply, :ok, Map.put(slots, pid, {instance, Process.monitor(pid)})}
    end
  end

  @impl true
  def handle_cast({:release, pid}, slots) do
    case Map.pop(slots, pid) do
      {nil, _} ->
        {:noreply, slots}

      {{_, ref}, slots} ->
        Process.demonitor(ref, [:flush])
        {:noreply, slots}
    end
  end

  @impl true
  def handle_info({:DOWN, _, :process, pid, _}, slots), do: {:noreply, Map.delete(slots, pid)}
end
