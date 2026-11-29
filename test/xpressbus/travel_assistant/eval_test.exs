defmodule Xpressbus.TravelAssistant.EvalTest do
  use ExUnit.Case, async: true

  alias Xpressbus.TravelAssistant.Eval

  test "the deterministic assistant accuracy suite meets the target" do
    result = Eval.run()

    assert result.total >= 10
    assert result.accuracy >= Eval.target(), inspect(result.failures)
  end
end
