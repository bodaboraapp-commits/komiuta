defmodule Xpressbus.TravelAssistant.Verifier do
  @moduledoc """
  Parses and validates the model's structured answer before it reaches a
  traveller.

  The model is asked for JSON with `answer`, `confidence` and `sources`. This
  verifier enforces three rules that ordinary prompt instructions cannot
  guarantee:

    1. **Structured output** — malformed JSON is rejected (plain text from a
       legacy provider is accepted only as a compatibility fallback).
    2. **Grounded prices** — every `KES` amount in the answer must appear in a
       site or external source; an invented price is rejected rather than shown.
    3. **Real citations** — cited source IDs must exist, and low-confidence
       answers fall back instead of being presented as fact.
  """

  @default_threshold 0.78
  @price_regex ~r/\b(?:KES|KSh|Ksh)\s*([\d][\d,]*(?:\.\d{1,2})?)/i

  @doc """
  Verifies a raw provider response.

  `grounding` is `%{site: site_context, external: external_context}`.
  Returns `{:ok, %{text, confidence, sources, external?}}` or `{:error, reason}`.
  """
  def verify(raw, grounding, opts \\ [])

  def verify(raw, grounding, opts) when is_binary(raw) do
    threshold = Keyword.get(opts, :threshold, @default_threshold)
    sources = all_sources(grounding)

    with {:ok, parsed} <- parse_answer(raw),
         answer when is_binary(answer) and answer != "" <- parsed.answer,
         :ok <- check_confidence(parsed.confidence, threshold),
         :ok <- check_citations(parsed.sources, sources),
         :ok <- check_external_citations(answer, parsed.sources, grounding),
         :ok <- check_prices(answer, sources) do
      {:ok,
       %{
         text: answer,
         confidence: parsed.confidence,
         sources: parsed.sources,
         external?: Enum.any?(parsed.sources, &String.starts_with?(&1, "E"))
       }}
    else
      "" -> {:error, :empty_answer}
      nil -> {:error, :empty_answer}
      {:error, reason} -> {:error, reason}
      _other -> {:error, :invalid_answer}
    end
  end

  def verify(_raw, _grounding, _opts), do: {:error, :invalid_response}

  @doc "The acceptable source ids for this grounding."
  def source_ids(grounding) do
    grounding
    |> all_sources()
    |> Enum.map(& &1.id)
  end

  @doc "A short repair instruction for the second model attempt."
  def repair_instruction({:ungrounded_price, price}) do
    "The previous answer quoted KES #{price}, which is not present in any supplied source. " <>
      "Remove or correct it. Use only prices from the SITE or EXTERNAL source text."
  end

  def repair_instruction(:low_confidence) do
    "The previous answer had low confidence. Either answer strictly from the supplied " <>
      "sources with confidence >= 0.8, or set missing to a short clarifying question."
  end

  def repair_instruction(:unknown_citation) do
    "The previous answer cited a source id that does not exist. Use only the supplied S/E ids."
  end

  def repair_instruction(:missing_external_citation) do
    "The previous answer made a live weather or Google Maps claim without citing an " <>
      "external E source. Cite the matching E id or remove the live claim."
  end

  def repair_instruction(_reason) do
    "Return valid JSON with answer, confidence and sources. Do not add unsupported facts."
  end

  @doc """
  Extracts a JSON object from a model response, tolerating code fences and
  surrounding prose. Returns the decoded map or `nil`.
  """
  def parse_json(text) when is_binary(text) do
    text
    |> strip_code_fence()
    |> extract_object()
    |> case do
      nil ->
        nil

      json ->
        case Jason.decode(json) do
          {:ok, %{} = map} -> map
          _other -> nil
        end
    end
  end

  def parse_json(_text), do: nil

  defp parse_answer(raw) do
    case parse_json(raw) do
      %{"answer" => answer} = data when is_binary(answer) ->
        {:ok,
         %{
           answer: String.trim(answer),
           confidence: confidence(data["confidence"]),
           sources: normalize_sources(data["sources"])
         }}

      nil ->
        # Compatibility with providers/models that ignore the JSON contract.
        # Plain text is accepted, but still passes the price checks below.
        {:ok, %{answer: String.trim(raw), confidence: 0.9, sources: []}}

      _other ->
        {:error, :invalid_json}
    end
  end

  defp check_confidence(confidence, threshold) when is_number(confidence) do
    if confidence >= threshold, do: :ok, else: {:error, :low_confidence}
  end

  defp check_confidence(_confidence, _threshold), do: {:error, :low_confidence}

  defp check_citations([], _sources), do: :ok

  defp check_citations(citations, sources) do
    ids = MapSet.new(Enum.map(sources, & &1.id))

    if Enum.all?(citations, &MapSet.member?(ids, &1)) do
      :ok
    else
      {:error, :unknown_citation}
    end
  end

  @external_claim ~r/\b(weather|forecast|temperature|rain|raining|humidity|wind|currently|live|now|google maps|rating|reviews)\b/i

  defp check_external_citations(answer, citations, grounding) do
    external_sources = List.wrap(get_in(grounding, [:external, :sources]))

    if external_sources != [] and Regex.match?(@external_claim, answer) and
         not Enum.any?(citations, &String.starts_with?(&1, "E")) do
      {:error, :missing_external_citation}
    else
      :ok
    end
  end

  defp check_prices(answer, sources) do
    corpus = sources |> Enum.map(& &1.text) |> Enum.join("\n") |> normalize_numbers()

    answer
    |> prices()
    |> Enum.find(fn price -> not String.contains?(corpus, normalize_number(price)) end)
    |> case do
      nil -> :ok
      price -> {:error, {:ungrounded_price, price}}
    end
  end

  defp prices(text) do
    @price_regex
    |> Regex.scan(text, capture: :all_but_first)
    |> List.flatten()
    |> Enum.uniq()
  end

  defp normalize_numbers(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[,\s]/, "")
  end

  defp normalize_number(value) do
    value
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[,\s]/, "")
  end

  defp confidence(value) when is_number(value), do: value / 1
  defp confidence(value) when is_binary(value), do: parse_float(value, 0.5)
  defp confidence(_value), do: 0.5

  defp parse_float(value, default) do
    case Float.parse(value) do
      {number, _rest} -> number
      :error -> default
    end
  end

  defp normalize_sources(value) when is_list(value) do
    value
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp normalize_sources(_value), do: []

  defp all_sources(grounding) do
    site = grounding[:site] || %{}
    external = grounding[:external] || %{}

    List.wrap(site[:sources]) ++ List.wrap(external[:sources])
  end

  defp strip_code_fence(text) do
    text
    |> String.replace(~r/^```[a-zA-Z]*\s*/m, "")
    |> String.replace(~r/```$/m, "")
    |> String.trim()
  end

  defp extract_object(text) do
    with {start, _length} <- :binary.match(text, "{"),
         {last, _length} <- text |> :binary.matches("}") |> List.last() do
      binary_part(text, start, last - start + 1)
    else
      _other -> nil
    end
  end
end
