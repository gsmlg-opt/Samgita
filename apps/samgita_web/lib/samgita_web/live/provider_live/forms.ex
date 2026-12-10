defmodule SamgitaWeb.ProviderLive.Forms do
  @moduledoc false

  def error(%Ecto.Changeset{errors: errors}) do
    Enum.map_join(errors, ", ", fn {field, {message, opts}} ->
      message =
        Regex.replace(~r/%{(\w+)}/, message, fn original, name ->
          Enum.find_value(opts, original, fn {key, value} ->
            to_string(key) == name && to_string(value)
          end)
        end)

      "#{field} #{message}"
    end)
  end

  def error(%Samgita.Error{message: message}), do: message
  def error(%{"code" => code}), do: error(code)

  def error(code) when is_atom(code) or is_binary(code),
    do: code |> to_string() |> String.replace("_", " ") |> String.capitalize()

  def error(_), do: "The provider host could not complete the request."

  def options(rows), do: Enum.map(rows, &{&1.id, &1.name})

  def csv(value),
    do:
      value
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

  def select(options, value, default \\ nil) do
    ids = Enum.map(options, &elem(&1, 0))
    Enum.find([value, default | Enum.take(ids, 1)], &(&1 in ids))
  end
end
