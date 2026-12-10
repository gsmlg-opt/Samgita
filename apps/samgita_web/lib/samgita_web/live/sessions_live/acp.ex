defmodule SamgitaWeb.SessionsLive.ACP do
  @moduledoc false
  use SamgitaWeb, :live_view
  @behaviour SamgitaWeb.SessionsLive.Driver
  alias Samgita.CLIProviders
  alias SamgitaWeb.ProviderLive.Forms

  @chat "session-chat"

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    session = CLIProviders.enabled?() && CLIProviders.get_session(id)

    instance =
      session && Enum.find(CLIProviders.list_instances(), &(&1.id == session.instance_id))

    label = if instance, do: instance.name, else: "Provider"
    error = unless session, do: "This interactive session is unavailable."

    {:ok,
     assign(socket,
       page_title: label,
       session: session,
       conversation_id: id,
       provider: label,
       snapshot: %{},
       connected_to_host: false,
       read_ref: nil,
       timer: nil,
       read_error: error,
       action_error: nil
     )}
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, read(socket)}

  @impl true
  def handle_info(:read_session, socket), do: {:noreply, socket |> assign(timer: nil) |> read()}
  def handle_info(_, socket), do: {:noreply, socket}

  @impl true
  def handle_async({:attach, ref}, _result, %{assigns: %{read_ref: current}} = socket)
      when ref != current,
      do: {:noreply, socket}

  def handle_async({:attach, _}, {:ok, {:ok, snapshot}}, socket) do
    changed = socket.assigns.snapshot != snapshot || !socket.assigns.connected_to_host

    socket =
      assign(socket, snapshot: snapshot, connected_to_host: true, read_ref: nil, read_error: nil)

    {:noreply, schedule(if(changed, do: publish(socket), else: socket))}
  end

  def handle_async({:attach, _}, {:ok, {:error, error}}, socket),
    do: {:noreply, lost(socket, Forms.error(error))}

  def handle_async({:attach, _}, {:exit, _}, socket),
    do: {:noreply, lost(socket, "Host unavailable")}

  defp lost(socket, error) do
    socket
    |> assign(connected_to_host: false, read_ref: nil, read_error: error)
    |> publish()
    |> schedule()
  end

  defp schedule(socket) do
    delay =
      if socket.assigns.connected_to_host &&
           socket.assigns.snapshot["status"] in ~w(opening running stopping),
         do: 500,
         else: 3000

    assign(socket, timer: Process.send_after(self(), :read_session, delay))
  end

  defp read(socket) do
    a = socket.assigns

    if connected?(socket) && a.session && is_nil(a.read_ref) do
      if a.timer, do: Process.cancel_timer(a.timer)

      cursor =
        if a.snapshot["generation"],
          do: %{generation: a.snapshot["generation"], cursor: a.snapshot["cursor"]}

      ref = make_ref()
      id = a.session.id

      socket
      |> assign(read_ref: ref, timer: nil)
      |> start_async({:attach, ref}, fn -> CLIProviders.attach(id, cursor) end)
    else
      socket
    end
  end

  defp refresh(socket) do
    socket =
      if ref = socket.assigns.read_ref do
        socket |> cancel_async({:attach, ref}) |> assign(read_ref: nil)
      else
        socket
      end

    read(socket)
  end

  @impl true
  def prompt(%{"text" => text, "command_id" => id, "generation" => gen}, socket)
      when is_binary(text) do
    if allowed?(socket.assigns, "prompt") && socket.assigns.snapshot["status"] == "ready" do
      command(socket, id, "prompt", %{"text" => text, "generation" => gen})
    else
      unavailable(socket)
    end
  end

  def prompt(_, socket), do: unavailable(socket)

  @impl true
  def stop(%{"generation" => gen, "turn_id" => turn_id, "command_id" => id}, socket) do
    if allowed?(socket.assigns, "cancel") && socket.assigns.snapshot["status"] == "running" do
      command(socket, id, "cancel", %{"generation" => gen, "turn_id" => turn_id})
    else
      unavailable(socket)
    end
  end

  def stop(_, socket), do: unavailable(socket)

  @impl true
  def decide(
        %{
          "request_id" => key,
          "decision_id" => occurrence,
          "decision" => option,
          "generation" => gen,
          "command_id" => id
        },
        socket
      ) do
    if allowed?(socket.assigns, "decide") do
      command(socket, id, "decide", %{
        "generation" => gen,
        "request_id" => key,
        "decision_id" => occurrence,
        "option_id" => option
      })
    else
      unavailable(socket)
    end
  end

  def decide(_, socket), do: unavailable(socket)

  defp command(socket, id, op, payload) do
    case CLIProviders.command(socket.assigns.session.id, id, op, payload) do
      {:ok, snapshot} ->
        {:reply, %{status: "ok"},
         socket |> assign(snapshot: snapshot, action_error: nil) |> publish() |> refresh()}

      {:error, error} ->
        message = Forms.error(error)

        {:reply,
         %{
           status: "error",
           message: message,
           code: if(error in ["command_conflict", :command_conflict], do: "command_conflict")
         }, socket |> assign(action_error: message) |> refresh()}
    end
  end

  defp unavailable(socket),
    do:
      {:reply,
       %{
         status: "error",
         message: "This operation is unavailable for the current session state."
       }, socket}

  @impl true
  def sync(_, socket), do: {:reply, %{status: "ok"}, socket |> publish() |> read()}

  @impl true
  def handle_event("close", %{"generation" => gen}, socket) do
    if allowed?(socket.assigns, "close") && socket.assigns.snapshot["status"] == "ready",
      do: action(socket, CLIProviders.close(socket.assigns.session.id, gen)),
      else: {:noreply, socket}
  end

  def handle_event("recover", %{"generation" => generation}, socket) do
    if recoverable?(socket.assigns),
      do: action(socket, CLIProviders.recover(socket.assigns.session.id, generation)),
      else: {:noreply, socket}
  end

  def handle_event("reconcile", %{"generation" => gen, "command" => id}, socket) do
    if socket.assigns.session && socket.assigns.snapshot["status"] == "uncertain",
      do: action(socket, CLIProviders.reconcile(socket.assigns.session.id, gen, id)),
      else: {:noreply, socket}
  end

  def handle_event("retry-read", _, socket), do: {:noreply, refresh(socket)}
  def handle_event(_, _, socket), do: unavailable(socket)

  defp action(socket, {:ok, _}), do: {:noreply, socket |> assign(action_error: nil) |> refresh()}

  defp action(socket, {:error, error}),
    do: {:noreply, socket |> assign(action_error: Forms.error(error)) |> refresh()}

  defp allowed?(a, action),
    do: a.connected_to_host && get_in(a.snapshot, ["capabilities", action]) == true

  defp recoverable?(a),
    do: a.session && a.snapshot["can_recover"] == true && allowed?(a, "recover")

  defp publish(socket) do
    a = socket.assigns
    messages = messages(a.snapshot, a.provider, allowed?(a, "decide"))

    push_event(socket, "chat:event", %{
      id: @chat,
      type: "chat.snapshot",
      conversation_id: a.conversation_id,
      messages: messages,
      sequences: Map.new(messages, &{&1["id"], 1}),
      admission: admission(a),
      runtime: runtime(a),
      metadata: metadata(a)
    })
  end

  defp admission(a),
    do: %{
      canSubmit: allowed?(a, "prompt") && a.snapshot["status"] == "ready",
      allowWhileStreaming: false
    }

  defp runtime(a), do: %{active: a.snapshot["status"] in ["running", "stopping"]}

  defp metadata(a),
    do: %{
      provider: a.provider,
      acp: true,
      host: a.provider,
      connected: a.connected_to_host,
      generation: a.snapshot["generation"],
      turn_id: a.snapshot["command_id"],
      can_stop: allowed?(a, "cancel") && a.snapshot["status"] == "running"
    }

  def messages(snapshot, provider, can_decide) do
    items = Enum.map(snapshot["items"] || [], &item(&1, provider))

    requests =
      for req <- snapshot["pending"] || [] do
        %{
          "key" => req["decision_id"],
          "decision_id" => req["decision_id"],
          "request_id" => req["request_id"],
          "generation" => snapshot["generation"],
          "title" => get_in(req, ["tool", "title"]) || "Permission requested",
          "answerable" => can_decide,
          "options" =>
            for(
              option <- req["options"] || [],
              do: %{"id" => option["optionId"], "label" => option["name"]}
            )
        }
      end

    if requests == [],
      do: items,
      else:
        items ++
          [
            %{
              "id" => "pending-requests",
              "role" => "assistant",
              "author" => provider,
              "content" => "",
              "status" => "complete",
              "requests" => requests
            }
          ]
  end

  # ACP select options can be grouped. Preserve the native ordering and labels.
  defp choices(options) when is_list(options) do
    Enum.flat_map(options, fn
      %{"options" => group} ->
        choices(group)

      %{"value" => value, "name" => name} when is_binary(value) and is_binary(name) ->
        [{value, name}]

      _ ->
        []
    end)
  end

  defp choices(_), do: []

  defp option_value(option),
    do:
      List.keyfind(
        choices(option["options"]),
        option["currentValue"],
        0,
        {nil, option["currentValue"]}
      )
      |> elem(1)

  defp item(%{"kind" => kind} = item, provider) when kind in ["user", "assistant"] do
    %{
      "id" => item["id"],
      "role" => kind,
      "author" => if(kind == "user", do: "You", else: provider),
      "content" => item["text"] || "",
      "status" => "complete"
    }
  end

  defp item(item, provider) do
    tool =
      Map.merge(item, %{
        "name" => item["title"] || item["kind"],
        "kind" => if(item["kind"] == "thought", do: "reasoning", else: item["kind"]),
        "status" => tool_status(item["status"])
      })

    %{
      "id" => item["id"],
      "role" => "assistant",
      "author" => provider,
      "content" => "",
      "status" => "complete",
      "tools" => [tool]
    }
  end

  defp tool_status("completed"), do: "success"
  defp tool_status("failed"), do: "error"
  defp tool_status("in_progress"), do: "running"
  defp tool_status(_), do: "pending"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, chat_id: @chat)

    ~H"""
    <section class="flex flex-col gap-4" aria-labelledby="session-title">
      <header class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 id="session-title" class="text-2xl font-bold">{@provider}</h1>
          <p :if={@session} class="break-all text-sm text-on-surface-variant">
            {@snapshot["native_id"] || @session.native_id || @conversation_id} · {@snapshot["status"] ||
              @session.status}
          </p>
        </div>
        <.dm_btn
          :if={allowed?(assigns, "close") && @snapshot["status"] == "ready"}
          phx-click="close"
          phx-value-generation={@snapshot["generation"]}
          phx-disable-with="Closing…"
        >
          Release CLI process
        </.dm_btn>
        <.dm_link :if={@session} navigate={~p"/projects/#{@session.project_id}"}>Back to project</.dm_link>
      </header>
      <p :if={@read_error} role="alert" class="text-error">{@read_error}</p>
      <.dm_btn :if={@session && @read_error} phx-click="retry-read">Reconnect to host</.dm_btn>
      <p :if={@action_error} role="alert" class="text-error">{@action_error}</p>
      <p :if={@snapshot["history_truncated"]} role="status">
        Showing the available host snapshot. Earlier output is incomplete.
      </p>
      <div :if={@snapshot["status"] == "uncertain"} class="space-y-2">
        <p role="status">
          Execution result is uncertain. Check the original workspace and CLI history before acknowledging this command.
        </p>
        <.dm_btn
          :if={@snapshot["command_id"] && @connected_to_host}
          phx-click="reconcile"
          phx-value-generation={@snapshot["generation"]}
          phx-value-command={@snapshot["command_id"]}
        >
          Acknowledge checked result
        </.dm_btn>
      </div>
      <p :if={@snapshot["status"] == "interrupted"}>
        {if @snapshot["error"] == "closed",
          do: "CLI process released.",
          else: "The CLI process was interrupted."}
        <span :if={@snapshot["error"] && @snapshot["error"] != "closed"}>{Forms.error(
          @snapshot["error"]
        )}</span>
      </p>
      <p :if={@snapshot["stop_reason"] && @snapshot["status"] == "ready"} role="status">
        Last turn: {Forms.error(@snapshot["stop_reason"])}
      </p>
      <.dm_btn
        :if={recoverable?(assigns)}
        phx-click="recover"
        phx-value-generation={@snapshot["generation"]}
        phx-disable-with="Restoring…"
      >
        Restore native session
      </.dm_btn>
      <p :if={@snapshot["status"] == "stopping"} role="status">Stopping the current turn…</p>
      <dl :if={(@snapshot["config_options"] || []) != []} class="flex flex-wrap gap-4 text-sm">
        <div
          :for={option <- @snapshot["config_options"]}
          :if={is_map(option) && is_binary(option["currentValue"])}
        >
          <dt>{option["name"] || option["id"]}</dt>
          <dd>{option_value(option)}</dd>
          <details :if={choices(option["options"]) != []}>
            <summary>Available choices</summary>
            <ul>
              <li :for={{_id, label} <- choices(option["options"])}>{label}</li>
            </ul>
          </details>
        </div>
      </dl>
      <.dm_react_chat
        :if={@session}
        id={@chat_id}
        hook="SessionChat"
        conversation_id={@conversation_id}
        label={@provider <> " session"}
        messages={[]}
        runtime={runtime(assigns)}
        metadata={metadata(assigns)}
        actions={%{decide: "chat.decide"}}
        admission={admission(assigns)}
        class="block h-[calc(100dvh-14rem)] min-h-96"
      />
    </section>
    """
  end
end
