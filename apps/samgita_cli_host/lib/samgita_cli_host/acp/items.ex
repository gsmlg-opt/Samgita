defmodule SamgitaCliHost.ACP.Items do
  @moduledoc false

  @kinds %{
    "agent_message_chunk" => "assistant",
    "user_message_chunk" => "user",
    "agent_thought_chunk" => "thought"
  }

  # Consecutive chunks without native IDs form a single item. An intervening
  # tool, role change, new turn or generation opens another item.
  def project(
        %{"sessionUpdate" => kind, "content" => %{"type" => "text", "text" => text}} = update,
        state
      )
      when is_map_key(@kinds, kind) and is_binary(text) do
    role = @kinds[kind]
    group = {role, update["messageId"]}

    {serial, id} =
      case state.chunk do
        {^group, id} -> {state.serial, id}
        _ -> {state.serial + 1, "#{state.item_namespace}/message-#{state.serial + 1}"}
      end

    history_turn =
      if state.phase == :load and role == "user" and serial != state.serial,
        do: state.history_turn + 1,
        else: state.history_turn

    {[%{"type" => "item", "kind" => role, "id" => id, "delta" => text}],
     %{state | chunk: {group, id}, serial: serial, history_turn: history_turn}}
  end

  def project(%{"sessionUpdate" => kind, "toolCallId" => id} = u, state)
      when kind in ["tool_call", "tool_call_update"] and is_binary(id) do
    turn = state.turn || "history-#{state.history_turn}"
    id = "#{state.item_namespace}/#{turn}/#{id}"

    tool =
      Map.merge(Map.take(u, ["title", "status"]), %{
        "type" => "item",
        "kind" => "tool",
        "id" => "tool-" <> id
      })

    parts =
      for {part, index} <- Enum.with_index(List.wrap(u["content"])), is_map(part) do
        case part do
          %{"type" => "diff", "path" => path, "newText" => new}
          when is_binary(path) and is_binary(new) ->
            %{
              "type" => "item",
              "kind" => "diff",
              "id" => "diff-#{id}-#{index}",
              "path" => path,
              "old_text" => part["oldText"],
              "new_text" => new
            }

          %{"type" => "content", "content" => %{"type" => "text", "text" => text}}
          when is_binary(text) ->
            %{"type" => "item", "kind" => "tool", "id" => "output-#{id}-#{index}", "text" => text}

          _ ->
            nil
        end
      end

    {[tool | Enum.reject(parts, &is_nil/1)], %{state | chunk: nil}}
  end

  def project(%{"sessionUpdate" => "config_option_update", "configOptions" => opts}, state)
      when is_list(opts),
      do: {[%{"type" => "config_options", "config_options" => opts}], state}

  def project(_, state), do: {[], state}
end
