defmodule Trogon.Test.TestOpenTelemetryTest do
  use ExUnit.Case, async: false
  use Trogon.Test

  require OpenTelemetry.Tracer, as: Tracer

  setup do
    TestOpenTelemetry.capture_spans()
  end

  describe "capture_spans/0" do
    test "exports a span the test ends to the test's mailbox" do
      Tracer.with_span("checkout", do: :ok)

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "checkout"))
    end

    test "exports a span another process ends" do
      Task.await(Task.async(fn -> Tracer.with_span("background", do: :ok) end))

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "background"))
    end

    test "raises when no span processor is running" do
      :ok = Application.stop(:opentelemetry)
      on_exit(fn -> {:ok, _} = Application.ensure_all_started(:opentelemetry) end)

      assert_raise ArgumentError, ~r/otel_simple_processor/, fn -> TestOpenTelemetry.capture_spans() end
    end

    test "leaves the mailbox checks alone" do
      Tracer.with_span("checkout", do: :ok)

      assert_receive {:span, _span}
      Trogon.Test.assert_empty_mailbox()
    end
  end

  describe "assert_receive_span/1" do
    test "returns the span it matched, with the parent it ran under" do
      Tracer.with_span "parent" do
        Tracer.with_span("child", do: :ok)
      end

      parent = TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "parent"))
      child = TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "child"))

      assert TestOpenTelemetry.span(child, :parent_span_id) == TestOpenTelemetry.span(parent, :span_id)
    end

    test "fails when no span matches" do
      assert_raise ExUnit.AssertionError, fn ->
        TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "never"), 10)
      end
    end
  end

  describe "refute_received_span/1" do
    test "passes when no span matches" do
      Tracer.with_span("checkout", do: :ok)

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "checkout"))
      TestOpenTelemetry.refute_received_span(TestOpenTelemetry.span(name: "checkout"))
    end
  end

  describe "attributes/1, events/1 and links/1" do
    test "read what the span recorded" do
      link = OpenTelemetry.link(Tracer.start_span("linked"), %{"link.kind" => "follows"})

      Tracer.with_span "checkout", %{attributes: %{"order.id" => "ord_1"}, links: [link]} do
        Tracer.add_event("charged", %{"amount" => 100})
      end

      span = TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "checkout"))

      assert TestOpenTelemetry.attributes(span) == %{"order.id" => "ord_1"}
      assert [event] = TestOpenTelemetry.events(span)
      assert TestOpenTelemetry.event(event, :name) == "charged"
      assert TestOpenTelemetry.attributes(event) == %{"amount" => 100}
      assert [link] = TestOpenTelemetry.links(span)
      assert TestOpenTelemetry.attributes(link) == %{"link.kind" => "follows"}
    end

    test "read events and links in the order they were added" do
      linked = [Tracer.start_span("first"), Tracer.start_span("second")]

      Tracer.with_span "checkout", %{links: Enum.map(linked, &OpenTelemetry.link/1)} do
        Tracer.add_event("reserved", %{})
        Tracer.add_event("charged", %{})
      end

      span = TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "checkout"))

      assert Enum.map(TestOpenTelemetry.events(span), &TestOpenTelemetry.event(&1, :name)) == ["reserved", "charged"]

      assert Enum.map(TestOpenTelemetry.links(span), &TestOpenTelemetry.link(&1, :span_id)) ==
               Enum.map(linked, &TestOpenTelemetry.span_ctx(&1, :span_id))
    end

    test "reads the status a span ended with" do
      Tracer.with_span "checkout" do
        Tracer.set_status(:error, "card declined")
      end

      span = TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "checkout"))

      assert TestOpenTelemetry.status(code: :error, message: "card declined") ==
               TestOpenTelemetry.span(span, :status)
    end
  end
end
