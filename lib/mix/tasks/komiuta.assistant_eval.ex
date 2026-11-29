defmodule Mix.Tasks.Komiuta.AssistantEval do
  @shortdoc "Runs the deterministic Chyllz assistant accuracy suite"

  @moduledoc """
  Runs the offline accuracy suite for the Chyllz assistant and exits non-zero
  when the measured accuracy is below the target.

      mix komiuta.assistant_eval
  """

  use Mix.Task

  alias Xpressbus.TravelAssistant.Eval

  @impl true
  def run(_args) do
    Mix.Task.run("app.start")
    result = Eval.run()

    Mix.shell().info("""
    Chyllz assistant accuracy
    -------------------------
    Passed: #{result.passed}/#{result.total}
    Accuracy: #{Float.round(result.accuracy * 100, 1)}%
    Target: #{Float.round(Eval.target() * 100, 1)}%
    """)

    Enum.each(result.failures, fn {name, text} ->
      Mix.shell().error("FAILED: #{name}\n#{text}\n")
    end)

    if result.accuracy < Eval.target() do
      Mix.raise("Assistant accuracy below target: #{Float.round(result.accuracy * 100, 1)}%")
    end
  end
end
