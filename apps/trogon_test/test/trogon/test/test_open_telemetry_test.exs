defmodule Trogon.Test.TestOpenTelemetryTest do
  use ExUnit.Case, async: true
  use Trogon.Test

  require OpenTelemetry.Tracer, as: Tracer

  setup do
    TestOpenTelemetry.capture_spans()
  end

  defp run_unlinked(fun) do
    {pid, ref} = spawn_monitor(fun)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
  end

  describe "capture_spans/0" do
    test "sends a span the test ends to the test's mailbox" do
      Tracer.with_span("checkout", do: :ok)

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "checkout"))
    end

    test "sends a span a process the test started ends" do
      Task.await(Task.async(fn -> Tracer.with_span("background", do: :ok) end))

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "background"))
    end

    test "sends a span another process ends on a trace the test propagated to it" do
      Tracer.with_span "enqueue" do
        ctx = OpenTelemetry.Ctx.get_current()

        run_unlinked(fn ->
          OpenTelemetry.Ctx.attach(ctx)
          Tracer.with_span("job", do: :ok)
        end)
      end

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "job"))
    end

    test "leaves out spans the test did not cause" do
      run_unlinked(fn -> Tracer.with_span("unrelated", do: :ok) end)
      Tracer.with_span("checkout", do: :ok)

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "checkout"))
      TestOpenTelemetry.refute_received_span(TestOpenTelemetry.span(name: "unrelated"))
    end

    test "leaves the mailbox checks alone" do
      Tracer.with_span("checkout", do: :ok)

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span())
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

  describe "assert_receive_spans/3" do
    test "returns the matching spans in the order they arrived, and keeps the others" do
      for name <- ["publish", "checkout", "publish"], do: Tracer.with_span(name, do: :ok)

      assert [_, _] = TestOpenTelemetry.assert_receive_spans(TestOpenTelemetry.span(name: "publish"), 2)
      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "checkout"))
    end

    test "fails when fewer spans match, and keeps the ones it received" do
      Tracer.with_span("publish", do: :ok)

      assert_raise ExUnit.AssertionError, ~r/expected 1 more span/, fn ->
        TestOpenTelemetry.assert_receive_spans(TestOpenTelemetry.span(name: "publish"), 2, 10)
      end

      TestOpenTelemetry.assert_receive_span(TestOpenTelemetry.span(name: "publish"))
    end
  end

  describe "collect_spans/1" do
    test "returns every span that arrived, in order" do
      for name <- ["first", "second"], do: Tracer.with_span(name, do: :ok)

      assert ["first", "second"] = Enum.map(TestOpenTelemetry.collect_spans(50), &TestOpenTelemetry.span(&1, :name))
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
