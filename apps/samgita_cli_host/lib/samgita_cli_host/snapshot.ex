defmodule SamgitaCliHost.Snapshot do
  @moduledoc false
  @history_bytes 384 * 1024
  @history_items 256
  @buffer_bytes 256 * 1024

  def new(record, status) do
    %{
      "session_id" => record["session_id"],
      "instance_id" => record["instance_id"],
      "native_id" => record["native_id"],
      "generation" => Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false),
      "cursor" => 0,
      "status" => status,
      "items" => get_in(record, ["checkpoint", "items"]) || [],
      "pending" => [],
      "capabilities" => record["capabilities"] || %{},
      "config_options" => [],
      "command_id" => get_in(record, ["active", "id"]),
      "history_truncated" =>
        get_in(record, ["checkpoint", "history_truncated"]) == true or
          (record["active"] != nil and record["checkpoint"] != nil)
    }
  end

  def bump(snapshot), do: Map.update!(snapshot, "cursor", &(&1 + 1))

  def item(snapshot, %{"id" => id} = update) do
    update = Map.take(update, ~w(id kind text delta title status path old_text new_text))
    {before, after_item} = Enum.split_while(snapshot["items"], &(&1["id"] != id))

    {previous, rest} =
      case after_item do
        [entry | tail] -> {entry, tail}
        [] -> {%{}, []}
      end

    entry =
      case Map.pop(update, "delta") do
        {delta, fields} when is_binary(delta) ->
          previous |> Map.merge(fields) |> Map.put("text", (previous["text"] || "") <> delta)

        {_, fields} ->
          Map.merge(previous, fields)
      end

    {entry, clipped?} =
      Enum.reduce(entry, {%{}, false}, fn {key, value}, {acc, flag} ->
        if is_binary(value) and byte_size(value) > 32_768 do
          # Characters that span the boundary are omitted from the retained tail.
          tail = binary_part(value, byte_size(value) - 32_768, 32_768)
          {Map.put(acc, key, safe_tail(tail)), true}
        else
          {Map.put(acc, key, value), flag}
        end
      end)

    {items, dropped?} = trim(before ++ [entry | rest])

    snapshot
    |> Map.put("items", items)
    |> Map.update!("history_truncated", &(&1 or clipped? or dropped?))
  end

  defp safe_tail(<<c, rest::binary>>) when c in 128..191, do: safe_tail(rest)
  defp safe_tail(tail), do: tail

  defp trim(items) do
    {tail, _, truncated?} =
      items
      |> Enum.reverse()
      |> Enum.reduce_while({[], 0, false}, fn item, {acc, size, _} ->
        next = size + IO.iodata_length(JSON.encode_to_iodata!(item))

        if next > @history_bytes or length(acc) >= @history_items,
          do: {:halt, {acc, size, true}},
          else: {:cont, {[item | acc], next, false}}
      end)

    {tail, truncated?}
  end

  # Browser reads use complete snapshots. Keep sequence coverage to signal lost deltas.
  def checkpoint(ring, snapshot, event) do
    seq = snapshot["cursor"]
    bytes = IO.iodata_length(JSON.encode_to_iodata!(event))
    {entries, used} = ring
    shrink(:queue.in({seq, bytes, event}, entries), used + bytes)
  end

  defp shrink(q, n) do
    if n > @buffer_bytes or :queue.len(q) > 128 do
      {{:value, {_, size, _}}, q} = :queue.out(q)
      shrink(q, n - size)
    else
      {q, n}
    end
  end

  def view(%{snapshot: s, ring: {q, _}, driver: driver}, params) do
    cursor = Map.get(params, "cursor", 0)
    generation = params["generation"]

    floor =
      case :queue.peek(q) do
        {:value, {n, _, _}} -> n - 1
        :empty -> s["cursor"]
      end

    gap =
      (generation != nil and generation != s["generation"]) or not is_integer(cursor) or
        cursor < floor or cursor > s["cursor"]

    events =
      if generation == s["generation"] and Map.has_key?(params, "cursor") and not gap do
        for {seq, _, event} <- :queue.to_list(q),
            seq > cursor,
            do: %{"cursor" => seq, "event" => event}
      else
        []
      end

    can_recover =
      driver == nil and s["status"] in ["interrupted", "uncertain"] and
        is_binary(s["native_id"]) and s["capabilities"]["recover"] == true

    s
    |> Map.put("can_recover", can_recover)
    |> Map.put("events", events)
    |> Map.put("gap", gap or s["history_truncated"])
    |> put_in(["capabilities", "close"], s["status"] in ["ready", "interrupted"])
  end
end
