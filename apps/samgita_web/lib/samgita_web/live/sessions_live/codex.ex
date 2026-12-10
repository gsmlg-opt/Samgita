defmodule SamgitaWeb.SessionsLive.Codex do
  @moduledoc """
  An interactive Codex session on one host: start a new session in a project
  folder or continue an existing one, send messages, watch Codex reply and work,
  answer its approval requests and stop a running turn.

  The conversation is the DuskMoon React chat (`dm_react_chat`): React owns the
  transcript and composer; this view pushes `chat:event` events (whole-message
  updates with per-message sequence numbers, or a snapshot) and answers the
  chat's `chat.send`, `chat.stop` and `chat.sync` requests.

  Codex owns the session. Samgita relays the operator's messages and decisions
  and renders the thread's live events; it stores no conversation and creates
  no Task or Attempt.
  """
  use SamgitaWeb, :live_view
  @behaviour SamgitaWeb.SessionsLive.Driver
  alias Samgita.{CodexHosts, Principal}
  alias SamgitaWeb.SessionsLive.Codex.Items

  @chat "session-chat"
  # Match the host driver's bounded event queue while a snapshot is in flight.
  @resume_event_limit 256
  @resume_event_bytes 8_388_608

  @impl true
  def mount(%{"host_id" => host_id} = params, _session, socket) do
    # Subscribe before reading status so a connection change cannot be missed.
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(Samgita.PubSub, CodexHosts.Runtime.topic())

    host = Enum.find(list_hosts(), &(&1["id"] == host_id))

    socket =
      if connected?(socket) and host,
        do:
          socket
          |> start_async(:models, fn -> CodexHosts.models(Principal.operator(), host_id) end)
          |> load_catalog(host_id, params["cwd"]),
        else: socket

    {:ok,
     assign(socket,
       page_title: "Session",
       host_id: host_id,
       host: host,
       thread_id: nil,
       subscribed: nil,
       title: nil,
       cwd: params["cwd"],
       items: [],
       running_turn: nil,
       settings: nil,
       # Model, effort and access chosen in the composer, applied by the next
       # turn start (and then kept by Codex for later turns).
       pending: %{},
       models: [],
       # Plugins and skills offered by the composer's Add menu, and the
       # session's goal.
       catalog: %{"plugins" => [], "skills" => []},
       goal: nil,
       settings_revision: 0,
       requests: [],
       ready: host_connected?(host) and is_nil(params["thread_id"]),
       resume_ref: nil,
       resume_events: [],
       resume_event_bytes: 0,
       error: if(host, do: nil, else: "This Codex host does not exist."),
       # The chat's conversation is fixed for the life of its React root; a new
       # session keeps it when the URL changes to the created thread.
       conversation_id: params["thread_id"] || "new-" <> Ecto.UUID.generate(),
       chat: %{messages: [], sequences: %{}, runtime: nil}
     )}
  end

  @impl true
  def handle_params(%{"thread_id" => thread_id}, _uri, socket) do
    if socket.assigns.thread_id == thread_id do
      {:noreply, socket}
    else
      {:noreply,
       socket
       |> assign(thread_id: thread_id, items: [])
       |> subscribe(thread_id)
       |> resume(thread_id)}
    end
  end

  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, title: socket.assigns.cwd && Path.basename(socket.assigns.cwd))}

  # The chat sends `{text}`; while Codex works, the message steers the running
  # turn. An error reply keeps the draft in the composer.
  @impl true
  def prompt(_params, %{assigns: %{ready: false}} = socket), do: restoring(socket)

  def prompt(%{"text" => text} = params, socket) do
    with {:ok, attachments} <- attachments(params["attachments"], socket.assigns.catalog),
         {:ok, socket} <- ensure_thread(socket),
         {:ok, turn_id} <-
           CodexHosts.send_message(
             Principal.operator(),
             socket.assigns.host_id,
             socket.assigns.thread_id,
             text,
             socket.assigns.running_turn,
             if(socket.assigns.running_turn, do: %{}, else: turn_settings(socket.assigns)),
             attachments
           ) do
      socket =
        socket
        |> applied()
        |> assign(error: nil, running_turn: socket.assigns.running_turn || turn_id)
        |> publish()

      {:reply, %{status: "ok"}, socket}
    else
      {:error, error} -> {:reply, %{status: "error", message: message(error)}, socket}
    end
  end

  @impl true
  def stop(_params, %{assigns: %{ready: false}} = socket), do: restoring(socket)

  def stop(_params, %{assigns: %{running_turn: turn_id}} = socket)
      when is_binary(turn_id) do
    case CodexHosts.interrupt(
           Principal.operator(),
           socket.assigns.host_id,
           socket.assigns.thread_id,
           turn_id
         ) do
      :ok -> {:reply, %{status: "ok"}, socket}
      {:error, error} -> {:reply, %{status: "error", message: message(error)}, socket}
    end
  end

  def stop(_params, socket), do: {:reply, %{status: "ok"}, socket}

  defp restoring(socket),
    do: {:reply, %{status: "error", message: "Wait for Codex to restore this session."}, socket}

  # A composer setting (access, model, reasoning effort) chosen for the next turn.
  @impl true
  def handle_event("chat.setting", %{"settingId" => id, "value" => value}, socket) do
    if Enum.any?(composer_settings(socket.assigns), fn setting ->
         setting.id == id and Enum.any?(setting.choices, &(&1.value == value))
       end) do
      socket =
        socket
        |> update(:pending, &choose(&1, id, value, socket.assigns))
        |> update(:settings_revision, &(&1 + 1))
        |> snapshot()

      {:reply, %{status: "ok", revision: socket.assigns.settings_revision, value: value}, socket}
    else
      {:reply, %{status: "error", message: "This choice is not available."}, socket}
    end
  end

  # The Add menu's plugins and skills; loaded in the background, refreshed on request.
  def handle_event("chat.catalog", _params, socket) do
    socket = load_catalog(socket, socket.assigns.host_id, socket.assigns.cwd)
    {:reply, Map.put(socket.assigns.catalog, "status", "ok"), socket}
  end

  # Files and folders on the Codex machine, starting at the project folder.
  def handle_event("chat.files", params, socket) do
    path = params["path"] || socket.assigns.cwd

    case CodexHosts.list_entries(Principal.operator(), socket.assigns.host_id, path) do
      {:ok, entries} ->
        {:reply,
         %{status: "ok", path: path, parent: parent(path), entries: Enum.take(entries, 500)},
         socket}

      {:error, error} ->
        {:reply, %{status: "error", message: message(error)}, socket}
    end
  end

  # A goal Codex keeps pursuing; a new session is created for it if needed.
  def handle_event("chat.goal", %{"objective" => objective}, socket) do
    with {:ok, socket} <- ensure_thread(socket),
         {:ok, goal} <-
           CodexHosts.set_goal(
             Principal.operator(),
             socket.assigns.host_id,
             socket.assigns.thread_id,
             objective
           ) do
      {:reply, %{status: "ok"}, socket |> assign(goal: goal) |> snapshot()}
    else
      {:error, error} -> {:reply, %{status: "error", message: message(error)}, socket}
    end
  end

  def handle_event("chat.goal_clear", _params, %{assigns: %{thread_id: thread_id}} = socket)
      when is_binary(thread_id) do
    case CodexHosts.clear_goal(Principal.operator(), socket.assigns.host_id, thread_id) do
      :ok -> {:reply, %{status: "ok"}, socket |> assign(goal: nil) |> snapshot()}
      {:error, error} -> {:reply, %{status: "error", message: message(error)}, socket}
    end
  end

  def handle_event("chat.goal_clear", _params, socket), do: {:reply, %{status: "ok"}, socket}

  def handle_event(event, _params, socket) when event in ["chat.retry", "chat.action"],
    do: {:reply, %{status: "error", message: "Not supported for Codex sessions."}, socket}

  # A failed recovery can be retried without resending any user message.
  @impl true
  def sync(_params, socket) do
    socket =
      if not socket.assigns.ready and is_nil(socket.assigns.resume_ref) and
           host_connected?(socket.assigns.host) and is_binary(socket.assigns.thread_id),
         do: resume(socket, socket.assigns.thread_id),
         else: socket

    {:reply, %{status: "ok"}, snapshot(socket)}
  end

  # A decision on a Codex request shown in the chat (`Chat.Request`). An error
  # reply keeps the request open.
  @impl true
  def decide(%{"key" => key, "decision" => decision}, socket) do
    case CodexHosts.respond_request(Principal.operator(), socket.assigns.host_id, key, decision) do
      :ok -> {:reply, %{status: "ok"}, close_request(socket, key)}
      {:error, error} -> {:reply, %{status: "error", message: message(error)}, socket}
    end
  end

  @impl true
  def handle_info({kind, _} = event, socket)
      when kind in [:codex_event, :codex_request, :codex_request_closed] do
    socket =
      cond do
        socket.assigns.resume_ref -> buffer_event(socket, event)
        socket.assigns.ready -> event |> apply_event(socket) |> publish()
        true -> socket
      end

    {:noreply, socket}
  end

  def handle_info({:codex_host_status, id, status}, %{assigns: %{host_id: id}} = socket) do
    previous = get_in(socket.assigns.host || %{}, ["status"])
    socket = update(socket, :host, &(&1 && Map.put(&1, "status", status)))

    socket =
      cond do
        status["state"] != "connected" ->
          assign(socket,
            ready: false,
            resume_ref: nil,
            resume_events: [],
            resume_event_bytes: 0,
            requests: []
          )

        is_nil(socket.assigns.thread_id) ->
          assign(socket, ready: true)

        previous["state"] != "connected" or previous["generation"] != status["generation"] ->
          resume(socket, socket.assigns.thread_id)

        true ->
          socket
      end

    {:noreply, snapshot(socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_async({:resume, ref}, _result, %{assigns: %{resume_ref: current}} = socket)
      when ref != current,
      do: {:noreply, socket}

  def handle_async({:resume, {_ref, retries}}, {:ok, {{:ok, thread}, requests, goal}}, socket) do
    cond do
      not needs_new_snapshot?(socket.assigns.resume_events, thread["turns"]) ->
        {:noreply, socket |> restore(thread, requests, goal) |> snapshot()}

      retries > 0 ->
        {:noreply, socket |> resume(socket.assigns.thread_id, retries - 1) |> snapshot()}

      true ->
        {:noreply,
         resume_failed(socket, "Session history is changing too quickly. Retry to restore it.")}
    end
  end

  def handle_async({:resume, _ref}, {:ok, {{:error, error}, _, _}}, socket),
    do: {:noreply, resume_failed(socket, message(error))}

  def handle_async({:resume, _ref}, {:exit, _}, socket),
    do: {:noreply, resume_failed(socket, message(nil))}

  def handle_async(:models, {:ok, {:ok, models}}, socket),
    do: {:noreply, socket |> assign(models: models) |> snapshot()}

  def handle_async(:models, _result, socket), do: {:noreply, socket}

  def handle_async(:catalog, {:ok, catalog}, socket),
    do: {:noreply, socket |> assign(catalog: catalog) |> snapshot()}

  def handle_async(:catalog, _result, socket), do: {:noreply, socket}

  defp needs_new_snapshot?(:overflow, _turns), do: true
  defp needs_new_snapshot?([], _turns), do: false

  defp needs_new_snapshot?(events, turns) do
    # Deltas have no offset. If the snapshot includes the same active item,
    # a fresh read is the only way to tell how much text the host has stored.
    active_ids =
      for %{"status" => "inProgress", "items" => items} <- turns,
          %{"id" => id} <- items,
          into: MapSet.new(),
          do: id

    Enum.any?(events, fn
      {:codex_event, %{"method" => method, "params" => %{"itemId" => id}}}
      when method in ["item/agentMessage/delta", "item/commandExecution/outputDelta"] ->
        MapSet.member?(active_ids, id)

      _ ->
        false
    end)
  end

  defp restore(socket, thread, requests, goal) do
    finalized =
      for turn <- thread["turns"],
          turn["status"] in ["completed", "failed", "interrupted"],
          into: MapSet.new(),
          do: turn["id"]

    events =
      socket.assigns.resume_events
      |> Enum.reverse()
      |> Enum.reject(&finalized_event?(&1, finalized))

    socket =
      assign(socket,
        title: thread["title"],
        cwd: thread["cwd"],
        items: Items.from_turns(thread["turns"]),
        running_turn: Items.running_turn(thread["turns"]),
        settings: thread["settings"],
        requests: requests,
        goal: goal,
        ready: true,
        resume_ref: nil,
        resume_events: [],
        resume_event_bytes: 0,
        error: nil
      )

    events
    |> Enum.reduce(socket, &apply_event/2)
    |> load_catalog(socket.assigns.host_id, thread["cwd"])
  end

  defp resume_failed(socket, message),
    do:
      socket
      |> assign(resume_ref: nil, resume_events: [], resume_event_bytes: 0, error: message)
      |> snapshot()

  defp buffer_event(%{assigns: %{resume_events: :overflow}} = socket, _event), do: socket

  defp buffer_event(socket, event) do
    bytes = socket.assigns.resume_event_bytes + :erlang.external_size(event)

    if length(socket.assigns.resume_events) >= @resume_event_limit or bytes > @resume_event_bytes do
      # Finish this read, then fetch a new snapshot. Never replay user input.
      assign(socket, resume_events: :overflow, resume_event_bytes: 0)
    else
      socket
      |> update(:resume_events, &[event | &1])
      |> assign(resume_event_bytes: bytes)
    end
  end

  defp finalized_event?({:codex_event, %{"params" => params}}, finalized),
    do: MapSet.member?(finalized, params["turnId"] || get_in(params, ["turn", "id"]))

  defp finalized_event?(_event, _finalized), do: false

  defp apply_event({:codex_event, wire}, socket), do: Items.apply_event(socket, wire)

  defp apply_event({:codex_request, request}, socket),
    do:
      update(socket, :requests, fn requests ->
        Enum.reject(requests, &(&1["key"] == request["key"])) ++ [request]
      end)

  defp apply_event({:codex_request_closed, key}, socket),
    do: update(socket, :requests, &Enum.reject(&1, fn request -> request["key"] == key end))

  # Push what changed since the last push: each new or changed message as a
  # `chat.message` with its next sequence number. Messages are only appended or
  # updated in place; anything else (or only a runtime change) is a snapshot.
  defp publish(socket) do
    %{chat: chat} = socket.assigns
    messages = chat_messages(socket.assigns)
    previous = Enum.map(chat.messages, & &1["id"])
    changed = Enum.reject(messages, &(&1 in chat.messages))

    cond do
      Enum.take(Enum.map(messages, & &1["id"]), length(previous)) != previous ->
        snapshot(socket)

      changed == [] and runtime(socket) == chat.runtime ->
        socket

      changed == [] ->
        snapshot(socket)

      true ->
        Enum.reduce(changed, socket, fn message, socket ->
          id = message["id"]
          sequence = Map.get(socket.assigns.chat.sequences, id, 0) + 1

          socket
          |> push_chat("chat.message", %{
            message_id: id,
            sequence: sequence,
            message: message
          })
          |> update(:chat, &put_in(&1, [:sequences, id], sequence))
        end)
        |> update(:chat, &%{&1 | messages: messages, runtime: runtime(socket)})
    end
  end

  defp chat_messages(assigns),
    do: Items.messages(assigns.items, assigns.running_turn != nil, assigns.requests)

  defp close_request(socket, key),
    do:
      socket
      |> update(:requests, &Enum.reject(&1, fn r -> r["key"] == key end))
      |> publish()

  defp snapshot(socket) do
    messages = chat_messages(socket.assigns)
    sequences = Map.new(messages, &{&1["id"], 1})

    socket
    |> push_chat("chat.snapshot", %{messages: messages, sequences: sequences})
    |> assign(chat: %{messages: messages, sequences: sequences, runtime: runtime(socket)})
  end

  defp push_chat(socket, type, payload),
    do:
      push_event(
        socket,
        "chat:event",
        Map.merge(payload, %{
          id: @chat,
          conversation_id: socket.assigns.conversation_id,
          type: type,
          runtime: runtime(socket),
          admission: admission(socket),
          metadata: metadata(socket.assigns)
        })
      )

  @doc false
  # The composer's context, as in the Codex app: project, where Codex runs and
  # whether it is connected, and the access, model and reasoning settings that
  # the next message will use.
  def metadata(assigns) do
    host = assigns.host || %{}
    current = current(assigns)

    %{
      project: assigns.cwd && Path.basename(assigns.cwd),
      host: host["machine_name"] || host["agent_name"],
      location: if(host["transport"] == "local", do: "Local", else: "Remote"),
      connected: get_in(host, ["status", "state"]) == "connected",
      recovering: assigns.resume_ref != nil,
      model: current["model"],
      effort: current["effort"],
      access: current["access"],
      full_access: current["access"] == "full",
      settings_revision: assigns.settings_revision,
      settings: composer_settings(assigns),
      # Chosen but not yet applied: takes effect with the next message.
      pending: assigns.pending != %{},
      plan: current["mode"] == "plan",
      goal: assigns.goal,
      can_attach: assigns.catalog["plugins"] != [] or assigns.catalog["skills"] != []
    }
  end

  # Shown by the composer's access menu (DuskMoon `ComposerSettings`); full
  # access carries the warning tone.
  @access_choices [
    %{
      value: "read_only",
      label: "Read only",
      description: "Codex can read files but not change them."
    },
    %{
      value: "default",
      label: "Default access",
      description: "Edits in this project; asks before anything else."
    },
    %{
      value: "full",
      label: "Full access",
      description: "Runs any command without asking. Use with care.",
      tone: "warning"
    }
  ]

  # What the session uses now (reported by Codex), overlaid with pending choices.
  defp current(assigns) do
    settings = assigns.settings || %{}
    default = Enum.find(assigns.models, & &1["default"]) || %{}

    Map.merge(
      %{
        "access" => CodexHosts.access_mode(settings["sandbox"]),
        "model" => settings["model"] || default["id"],
        "mode" => settings["mode"] || "default",
        "effort" => settings["reasoning_effort"] || default["default_effort"]
      },
      assigns.pending
    )
  end

  defp composer_settings(assigns) do
    current = current(assigns)
    model = Enum.find(assigns.models, &(&1["id"] == current["model"]))

    models =
      for(m <- assigns.models, do: %{value: m["id"], label: m["name"]})
      |> with_current(current["model"])

    efforts =
      for(e <- (model && model["efforts"]) || [], do: %{value: e, label: String.capitalize(e)})
      |> with_current(current["effort"])

    [
      %{id: "access", label: "Access", value: current["access"], choices: @access_choices},
      %{id: "model", label: "Model", value: current["model"] || "", choices: models},
      %{
        id: "mode",
        label: "Plan mode",
        value: current["mode"],
        choices: [%{value: "default", label: "Off"}, %{value: "plan", label: "Plan"}]
      },
      %{
        id: "effort",
        label: "Reasoning",
        value: current["effort"] || "",
        choices: efforts,
        # Ordered choices render as a slider; the default enables its reset.
        ordered: true,
        defaultValue: model && model["default_effort"]
      }
    ]
  end

  # The value in use stays selectable even when the list does not offer it.
  defp with_current(choices, nil), do: choices

  defp with_current(choices, value),
    do:
      if(Enum.any?(choices, &(&1.value == value)),
        do: choices,
        else: [%{value: value, label: value} | choices]
      )

  # A new model is sent with the effort shown for it: the current effort when
  # the model supports it, otherwise the model's default.
  defp choose(pending, "model", value, assigns) do
    model = Enum.find(assigns.models, &(&1["id"] == value)) || %{}
    effort = current(assigns)["effort"]

    effort =
      if effort in List.wrap(model["efforts"]), do: effort, else: model["default_effort"]

    pending
    |> Map.put("model", value)
    |> put_present("effort", effort)
  end

  defp choose(pending, id, value, _assigns), do: Map.put(pending, id, value)

  # After a turn starts with the pending choices, Codex keeps them.
  defp applied(%{assigns: %{pending: pending}} = socket) when pending == %{}, do: socket

  defp applied(%{assigns: %{running_turn: nil, pending: pending}} = socket) do
    sandbox =
      case pending["access"] do
        "read_only" -> "readOnly"
        "full" -> "dangerFullAccess"
        "default" -> "workspaceWrite"
        nil -> nil
      end

    settings =
      (socket.assigns.settings || %{})
      |> put_present("model", pending["model"])
      |> put_present("reasoning_effort", pending["effort"])
      |> put_present("sandbox", sandbox)
      |> put_present("mode", pending["mode"])

    assign(socket, settings: settings, pending: %{})
  end

  defp applied(socket), do: socket

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  # Stop shows while a turn runs; messages may still be sent to steer it.
  defp runtime(socket), do: %{active: socket.assigns.ready and socket.assigns.running_turn != nil}

  defp admission(socket), do: %{canSubmit: socket.assigns.ready, allowWhileStreaming: true}

  defp host_connected?(host), do: get_in(host || %{}, ["status", "state"]) == "connected"

  defp resume(socket, thread_id, retries \\ 2) do
    host_id = socket.assigns.host_id
    ref = {make_ref(), retries}

    socket
    |> assign(ready: false, resume_ref: ref, resume_events: [], resume_event_bytes: 0)
    |> start_async({:resume, ref}, fn ->
      result = CodexHosts.resume_thread(Principal.operator(), host_id, thread_id)
      {:ok, requests} = CodexHosts.pending_requests(Principal.operator(), host_id, thread_id)

      goal =
        case CodexHosts.goal(Principal.operator(), host_id, thread_id) do
          {:ok, goal} -> goal
          _ -> nil
        end

      {result, requests, goal}
    end)
  end

  defp load_catalog(socket, host_id, cwd) when is_binary(cwd) do
    start_async(socket, :catalog, fn ->
      plugins =
        case CodexHosts.plugins(Principal.operator(), host_id, cwd) do
          {:ok, plugins} -> plugins
          _ -> []
        end

      skills =
        case CodexHosts.skills(Principal.operator(), host_id, cwd) do
          {:ok, skills} -> skills
          _ -> []
        end

      %{"plugins" => plugins, "skills" => skills}
    end)
  end

  defp load_catalog(socket, _host_id, _cwd), do: socket

  # Plugins and skills attached in the composer must come from the catalog
  # Codex reported for this session.
  defp attachments(nil, _catalog), do: {:ok, []}

  defp attachments(list, catalog) when is_list(list) and length(list) <= 20 do
    Enum.reduce_while(list, {:ok, []}, fn
      %{"type" => "mention", "path" => path}, {:ok, acc} ->
        case Enum.find(catalog["plugins"], &(&1["path"] == path)) do
          nil ->
            {:halt, invalid(:attachments)}

          plugin ->
            {:cont,
             {:ok, acc ++ [%{"type" => "mention", "name" => plugin["name"], "path" => path}]}}
        end

      %{"type" => "skill", "path" => path}, {:ok, acc} ->
        case Enum.find(catalog["skills"], &(&1["path"] == path)) do
          nil ->
            {:halt, invalid(:attachments)}

          skill ->
            {:cont, {:ok, acc ++ [%{"type" => "skill", "name" => skill["name"], "path" => path}]}}
        end

      _, _ ->
        {:halt, invalid(:attachments)}
    end)
  end

  defp attachments(_list, _catalog), do: invalid(:attachments)

  defp invalid(field), do: {:error, Samgita.Error.new(:invalid, %{fields: [field]})}

  defp parent(path) do
    case Path.dirname(path) do
      ^path -> nil
      parent -> parent
    end
  end

  # Settings sent with the next turn. Plan mode overrides model and effort, so
  # it is sent with them whenever it changes or while it is on and they change.
  defp turn_settings(assigns) do
    {mode, pending} = Map.pop(assigns.pending, "mode")
    current = current(assigns)

    if mode || (current["mode"] == "plan" and Map.take(pending, ["model", "effort"]) != %{}),
      do:
        Map.put(pending, "mode", %{
          "mode" => current["mode"],
          "model" => current["model"],
          "effort" => current["effort"]
        }),
      else: pending
  end

  # A new session is created on the first message, in the chosen folder.
  defp ensure_thread(%{assigns: %{thread_id: id}} = socket) when is_binary(id), do: {:ok, socket}

  defp ensure_thread(socket) do
    case CodexHosts.start_thread(Principal.operator(), socket.assigns.host_id, socket.assigns.cwd) do
      {:ok, thread} ->
        socket =
          socket
          |> assign(
            thread_id: thread["id"],
            title: thread["title"] || socket.assigns.title,
            settings: thread["settings"]
          )
          |> subscribe(thread["id"])
          |> push_patch(
            to: ~p"/sessions/#{socket.assigns.host_id}/#{thread["id"]}",
            replace: true
          )

        {:ok, socket}

      error ->
        error
    end
  end

  defp subscribe(socket, thread_id) do
    if connected?(socket) and socket.assigns.subscribed != thread_id do
      if socket.assigns.subscribed,
        do: Phoenix.PubSub.unsubscribe(Samgita.PubSub, topic(socket, socket.assigns.subscribed))

      Phoenix.PubSub.subscribe(Samgita.PubSub, topic(socket, thread_id))
      assign(socket, subscribed: thread_id)
    else
      socket
    end
  end

  defp topic(socket, thread_id),
    do: CodexHosts.Runtime.thread_topic(socket.assigns.host_id, thread_id)

  defp list_hosts do
    {:ok, hosts} = CodexHosts.list(Principal.operator())
    hosts
  end

  defp message(%Samgita.Error{code: :codex_unavailable}),
    do: "Codex is not connected. Start it on the Agent page and try again."

  defp message(%Samgita.Error{code: :invalid}), do: "Write a message first."
  defp message(%Samgita.Error{code: :codex_request_failed}), do: "Codex rejected the request."
  defp message(_), do: "Codex could not be reached."

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :chat_id, @chat)

    ~H"""
    <section class="flex flex-col gap-4" aria-labelledby="session-title">
      <header class="flex flex-wrap items-start justify-between gap-4">
        <div class="min-w-0">
          <h1 id="session-title" class="truncate text-2xl font-bold">
            {@title || (@cwd && Path.basename(@cwd)) || "Session"}
          </h1>
          <p class="truncate text-sm text-on-surface-variant">
            <span :if={@host}>{@host["agent_name"]}</span>
            <code :if={@cwd} class="ml-2">{@cwd}</code>
          </p>
        </div>
        <.dm_link navigate={~p"/projects"} class="font-semibold">Back to Projects</.dm_link>
      </header>

      <p :if={@error} id="session-error" role="alert" class="text-error">{@error}</p>
      <.dm_btn
        :if={@error && @thread_id && !@ready && is_nil(@resume_ref) && host_connected?(@host)}
        phx-click="chat.sync"
      >
        Retry session restore
      </.dm_btn>

      <.dm_react_chat
        id={@chat_id}
        hook="SessionChat"
        conversation_id={@conversation_id}
        label="Codex session"
        messages={[]}
        runtime={%{active: false}}
        metadata={metadata(assigns)}
        actions={
          %{
            setting: "chat.setting",
            catalog: "chat.catalog",
            files: "chat.files",
            goal: "chat.goal",
            goal_clear: "chat.goal_clear",
            decide: "chat.decide"
          }
        }
        admission={%{canSubmit: @ready, allowWhileStreaming: true}}
        class="block h-[calc(100dvh-14rem)] min-h-96"
      />
    </section>
    """
  end
end
