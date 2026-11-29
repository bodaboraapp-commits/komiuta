defmodule Xpressbus.TravelAssistant do
  require Logger

  @moduledoc """
  Public API for the Chyllz AI travel assistant.

  The assistant has two engines and always returns an answer:

    1. **AI mode** — when `Xpressbus.AI` is configured with an API key, the
       Chat and Food tabs use an OpenAI-compatible model with a prompt grounded
       in the live Chyllz catalogue. Lens and Receipt use the vision model.
    2. **Local mode** — with no key (or if the provider errors/times out), the
       catalogue-grounded guide in `Xpressbus.TravelAssistant.Local` answers
       instead. Receipts are parsed deterministically, so the feature keeps
       working without sending any photo off the device.

  The module also exposes the small catalogue snapshot (`context/0`) and the
  copy used by the panel (greetings, quick prompts, tab guidance).
  """

  alias Xpressbus.Chyllz
  alias Xpressbus.AI

  alias Xpressbus.TravelAssistant.{
    ExternalSources,
    Knowledge,
    Local,
    Money,
    Prompt,
    Receipt,
    Verifier
  }

  @max_message_length 1_000

  @doc """
  Returns a bounded snapshot of the active Chyllz catalogue for grounding.

  The assistant never reaches outside these rows for recommendations, which is
  what keeps local and AI answers honest about prices and availability.
  """
  def context do
    %{
      hotels: Chyllz.hotels(limit: 16),
      hidden_gems: Chyllz.hidden_gems(limit: 16),
      car_hires: Chyllz.car_hires(limit: 16),
      events: Chyllz.upcoming_events(limit: 12),
      counts: Chyllz.counts(),
      generated_at: DateTime.utc_now()
    }
  end

  @doc "True when an external AI provider is configured."
  def provider_configured?, do: AI.configured?()

  @doc "Welcome message for a tab."
  def greeting(tab), do: Local.greeting(tab)

  @doc "Quick prompts for a tab's empty state."
  def suggestions(tab), do: Local.suggestions(tab)

  @doc """
  Answers a typed message.

  `tab` is one of `"chat"`, `"lens"`, `"receipt"` or `"food"`. `history` is the
  current thread (newest last). Options:

    * `:use_ai` — force local mode (tests / offline) when `false`
    * `:page` — human-readable page name for the prompt

  Returns a map with `:text`, `:cards`, `:action` and `:source`.
  """
  def respond(tab, prompt, history \\ [], context \\ nil, opts \\ []) do
    prompt = sanitize(prompt)
    context = context || context()
    history = List.wrap(history)
    local = Local.answer(tab, prompt, context, history)

    cond do
      prompt == "" ->
        local_reply(local)

      Keyword.get(opts, :use_ai, true) and tab in ["chat", "food"] and provider_configured?() ->
        case grounded_ai_reply(tab, prompt, history, context, opts) do
          {:ok, reply} ->
            attach_local_context(reply, local)

          {:error, reason} ->
            log_ai_fallback(reason)
            local_reply(local, degraded: true)
        end

      true ->
        local_reply(local)
    end
  end

  @doc """
  Handles a photo for the Lens or Receipt tab.

  `data_url` is a `data:` URL (base64) produced from the uploaded file. When
  vision is not configured, Lens falls back to caption matching and Receipt
  asks for pasted lines; nothing leaves the server.
  """
  def photo_reply(tab, data_url, caption, context \\ nil, opts \\ []) do
    context = context || context()
    caption = sanitize(caption)

    case tab do
      "lens" ->
        lens_photo(data_url, caption, context, opts)

      "receipt" ->
        receipt_photo(data_url, caption, context, opts)

      _other ->
        %{
          text: "Open the Lens or Receipt tab to use a photo.",
          cards: [],
          action: nil,
          source: :local
        }
    end
  end

  @doc """
  Parses pasted receipt text into a summary plus an assistant reply.

  Returns `%{ok: boolean, text: String.t(), receipt: summary | nil}`.
  """
  def parse_receipt_text(text) do
    case Receipt.parse(text) do
      {:ok, summary} ->
        %{ok: true, text: Receipt.summary_text(summary), receipt: summary}

      {:error, _reason} ->
        %{
          ok: false,
          text: """
          I couldn't find any amounts in that text yet. Paste the receipt lines with the price at the end, for example:

          Chapati 120
          Tilapia 850
          Total 970
          """,
          receipt: nil
        }
    end
  end

  @doc "Converts a parsed receipt into a running-log entry for the panel."
  def expense_entry(%{} = summary) do
    %{
      merchant: summary.merchant,
      date: summary.date,
      currency: summary.currency,
      total: summary.total,
      categories: summary.categories,
      items: summary.items
    }
  end

  @doc "Total of a running expense log as a Decimal."
  def expenses_total(expenses) do
    expenses
    |> List.wrap()
    |> Enum.reduce(Decimal.new(0), fn expense, total ->
      Decimal.add(total, Money.to_decimal(expense.total))
    end)
  end

  @doc "Formatted total for the receipt panel, or nil when nothing is logged."
  def expense_total_label([]), do: nil
  def expense_total_label(expenses), do: Money.format_with_code(expenses_total(expenses), "KES")

  @doc "Human-readable label for the local fallback, used by the UI footer."
  def engine_label, do: if(provider_configured?(), do: "Chyllz AI", else: "Chyllz Guide")

  # --- engines ---------------------------------------------------------------

  defp lens_photo(data_url, caption, context, opts) do
    cond do
      valid_data_url?(data_url) and provider_configured?() ->
        messages = [
          %{"role" => "system", "content" => Prompt.lens_system_prompt(context)},
          Prompt.lens_message(caption, data_url, context)
        ]

        local = Local.photo_reply(caption, context)

        case ai_vision(messages, opts) do
          {:ok, text} ->
            attach_local_context(%{text: text, cards: [], action: nil, source: :ai}, local)

          {:error, _reason} ->
            local_photo_reply(caption, context)
        end

      true ->
        local_photo_reply(caption, context)
    end
  end

  defp local_photo_reply(caption, context) do
    reply = Local.photo_reply(caption, context)
    local_reply(reply)
  end

  defp receipt_photo(data_url, caption, _context, opts) do
    cond do
      valid_data_url?(data_url) and provider_configured?() ->
        messages = [
          %{"role" => "system", "content" => Prompt.receipt_system_prompt()},
          Prompt.receipt_message(data_url)
        ]

        case ai_vision(messages, opts) do
          {:ok, text} ->
            case parse_receipt_json(text) do
              {:ok, summary} ->
                %{
                  text: Receipt.summary_text(summary),
                  cards: [],
                  action: nil,
                  source: :ai,
                  receipt: summary
                }

              {:error, reason} ->
                receipt_fallback(reason, caption)
            end

          {:error, _reason} ->
            receipt_fallback(:provider_error, caption)
        end

      true ->
        receipt_fallback(:no_vision, caption)
    end
  end

  defp receipt_fallback(_reason, caption) do
    case Receipt.parse(caption) do
      {:ok, summary} ->
        %{
          text: Receipt.summary_text(summary),
          cards: [],
          action: nil,
          source: :local,
          receipt: summary
        }

      {:error, _reason} ->
        %{
          text: """
          I can't read the photo directly in this setup — but I can still total your receipt if you paste the lines below, one item per line, with the price at the end.

          Chapati 120
          Tilapia 850
          Total 970
          """,
          cards: [],
          action: nil,
          source: :local
        }
    end
  end

  defp log_ai_fallback(reason) do
    Logger.warning("Chyllz AI fallback: #{fallback_reason(reason)}")
  end

  defp fallback_reason({:http_status, status, _body}), do: "provider_http_#{status}"
  defp fallback_reason(:not_configured), do: "not_configured"
  defp fallback_reason(:verification_failed), do: "verification_failed"
  defp fallback_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp fallback_reason(_reason), do: "provider_error"

  defp grounded_ai_reply(tab, prompt, history, context, opts) do
    site = Knowledge.site_context(prompt, context, history: history)

    external =
      if external_enabled?(opts) do
        ExternalSources.load(prompt, context, history: history)
      else
        %{sources: [], unavailable: [], location: nil}
      end

    grounding = %{site: site, external: external}

    case ai_chat(tab, prompt, history, site, external, opts) do
      {:ok, raw} ->
        case Verifier.verify(raw, grounding) do
          {:ok, verified} ->
            {:ok,
             %{
               text: verified.text,
               cards: [],
               action: nil,
               source: :ai,
               confidence: verified.confidence,
               citations: verified.sources
             }}

          {:error, reason} ->
            repair_ai_reply(tab, prompt, history, site, external, raw, reason, grounding, opts)
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp repair_ai_reply(tab, prompt, history, site, external, previous, reason, grounding, opts) do
    messages =
      Prompt.repair_messages(history, prompt, site, external, previous, reason,
        page: Keyword.get(opts, :page, "Chyllz"),
        tab: tab
      )

    case AI.chat(messages,
           max_tokens: 700,
           temperature: 0.15,
           max_attempts: 1,
           response_format: %{"type" => "json_object"}
         ) do
      {:ok, raw} ->
        case Verifier.verify(raw, grounding) do
          {:ok, verified} ->
            {:ok,
             %{
               text: verified.text,
               cards: [],
               action: nil,
               source: :ai,
               confidence: verified.confidence,
               citations: verified.sources
             }}

          {:error, _reason} ->
            {:error, :verification_failed}
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp ai_chat(tab, prompt, history, site, external, opts) do
    page = Keyword.get(opts, :page, "Chyllz")
    messages = Prompt.grounded_messages(history, prompt, site, external, page: page, tab: tab)

    options = [
      max_tokens: 700,
      temperature: 0.2,
      max_attempts: Keyword.get(opts, :max_attempts, 2),
      response_format: %{"type" => "json_object"}
    ]

    case AI.chat(messages, options) do
      # Some OpenAI-compatible gateways reject response_format. Retry once in
      # plain-text mode; the verifier still checks the result.
      {:error, {:http_status, status, _body}}
      when status in [400, 404, 422] ->
        AI.chat(messages, Keyword.delete(options, :response_format))

      other ->
        other
    end
  end

  defp external_enabled?(opts) do
    Keyword.get_lazy(opts, :external, fn ->
      :xpressbus
      |> Application.get_env(:travel_assistant, [])
      |> Keyword.get(:external, true)
    end)
  end

  defp ai_vision(messages, opts) do
    config = AI.config()

    AI.chat(messages,
      model: config.vision_model || config.model,
      max_tokens: Keyword.get(opts, :max_tokens, 700)
    )
  end

  defp parse_receipt_json(text) when is_binary(text) do
    text
    |> strip_code_fence()
    |> extract_json_object()
    |> case do
      nil ->
        {:error, :invalid_json}

      json ->
        case Jason.decode(json) do
          {:ok, %{"error" => _message}} ->
            {:error, :not_a_receipt}

          {:ok, %{"total" => total} = data}
          when is_number(total) or is_binary(total) ->
            summary =
              Receipt.from_extracted(
                data["merchant"],
                data["date"],
                data["currency"],
                total,
                data["items"] || []
              )

            if Decimal.compare(summary.total, 0) == :gt do
              {:ok, summary}
            else
              {:error, :no_total}
            end

          {:ok, _data} ->
            {:error, :bad_shape}

          {:error, _decode_error} ->
            {:error, :invalid_json}
        end
    end
  end

  defp parse_receipt_json(_text), do: {:error, :invalid_json}

  defp strip_code_fence(text) do
    text
    |> String.replace(~r/^```[a-zA-Z]*\s*/m, "")
    |> String.replace(~r/```$/m, "")
    |> String.trim()
  end

  defp extract_json_object(text) do
    with {start, _length} <- :binary.match(text, "{"),
         {last, _length} <- text |> :binary.matches("}") |> List.last() do
      binary_part(text, start, last - start + 1)
    else
      _other -> nil
    end
  end

  # Match the model answer with the same catalogue cards and next action the
  # deterministic guide would show. This restores the images and clickable
  # catalogue links that travellers see in local mode.
  defp attach_local_context(reply, local) do
    cards =
      local
      |> Map.get(:cards, [])
      |> List.wrap()
      |> Enum.reject(&is_nil/1)
      |> Enum.take(3)

    %{reply | cards: cards, action: reply.action || Map.get(local, :action)}
  end

  defp local_reply(reply, opts \\ []) do
    %{
      text: reply.text,
      cards: reply.cards || [],
      action: reply.action,
      source: :local,
      degraded: Keyword.get(opts, :degraded, false)
    }
  end

  defp valid_data_url?(data_url) do
    is_binary(data_url) and String.starts_with?(data_url, "data:image/") and
      byte_size(data_url) > 50
  end

  defp sanitize(text) when is_binary(text) do
    text
    |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "")
    |> String.replace(~r/[^\S\n]+/, " ")
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
    |> String.slice(0, @max_message_length)
  end

  defp sanitize(_text), do: ""
end
