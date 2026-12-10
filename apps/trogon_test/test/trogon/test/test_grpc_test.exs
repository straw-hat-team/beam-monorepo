defmodule Trogon.Test.TestGRPCTest do
  use ExUnit.Case, async: true
  use MockGRPC
  use Trogon.Test

  alias Trogon.Test.Greeter.Handler
  alias Trogon.Test.Greeter.HelloReply
  alias Trogon.Test.Greeter.HelloRequest
  alias Trogon.Test.Greeter.Stub
  alias Trogon.Test.Recorder

  describe "build_stream/1" do
    test "builds a unary stream with empty headers by default" do
      stream = TestGRPC.build_stream()

      assert %GRPC.Server.Stream{grpc_type: :unary, http_request_headers: %{}, local: nil} = stream
      assert stream.payload == nil
    end

    test "builds a stream with the given options" do
      pid = self()

      stream =
        TestGRPC.build_stream(
          pid: pid,
          grpc_type: :server_stream,
          http_request_headers: %{"x-request-id" => "abc"},
          local: :context,
          payload: %{owner: pid}
        )

      assert %GRPC.Server.Stream{
               grpc_type: :server_stream,
               http_request_headers: %{"x-request-id" => "abc"},
               local: :context,
               payload: %{owner: ^pid}
             } = stream
    end

    test "records a reply and returns the stream" do
      stream = TestGRPC.build_stream()

      result = GRPC.Server.send_reply(stream, %HelloReply{message: "Hi"})

      assert result == stream
      TestGRPC.assert_receive_reply(%HelloReply{message: "Hi"})
      Trogon.Test.assert_empty_mailbox()
    end

    test "records a reply sent from another process in the pid it was given" do
      stream = TestGRPC.build_stream(pid: self())

      Task.await(Task.async(fn -> GRPC.Server.send_reply(stream, %HelloReply{message: "Hi"}) end))

      TestGRPC.assert_receive_reply(%HelloReply{message: "Hi"})
    end

    test "fails the test when it exits if a reply from a stream built in another process was never asserted" do
      test_pid = self()

      Task.await(
        Task.async(fn ->
          GRPC.Server.send_reply(TestGRPC.build_stream(pid: test_pid), %HelloReply{message: "Hi"})
        end)
      )

      assert_raise ExUnit.AssertionError, ~r/TestGRPC.*send_reply/s, &Recorder.verify!/0
      TestGRPC.assert_receive_reply(%HelloReply{message: "Hi"})
    end

    test "fails the test when it exits if a reply was never asserted" do
      stream = TestGRPC.build_stream()

      GRPC.Server.send_reply(stream, %HelloReply{message: "Hi"})

      assert_raise ExUnit.AssertionError, ~r/TestGRPC.*send_reply/s, &Recorder.verify!/0
      TestGRPC.assert_receive_reply(%HelloReply{message: "Hi"})
    end
  end

  describe "assert_receive_reply/1" do
    test "binds the variables of the pattern" do
      GRPC.Server.send_reply(TestGRPC.build_stream(), %HelloReply{message: "Hi"})

      TestGRPC.assert_receive_reply(%HelloReply{message: message})

      assert message == "Hi"
    end

    test "fails when no reply matches" do
      GRPC.Server.send_reply(TestGRPC.build_stream(), %HelloReply{message: "Hi"})

      assert_raise ExUnit.AssertionError, fn ->
        TestGRPC.assert_receive_reply(%HelloReply{message: "Bye"}, 10)
      end

      TestGRPC.assert_receive_reply(%HelloReply{})
    end
  end

  describe "interceptor_next/1" do
    test "returns :ok and records the request and the stream" do
      stream = TestGRPC.build_stream()
      request = %HelloRequest{name: "Ada"}

      result = TestGRPC.interceptor_next().(request, stream)

      assert result == :ok
      TestGRPC.assert_receive_interceptor_call(^request, ^stream)
      Trogon.Test.assert_empty_mailbox()
    end

    test "binds the variables of the patterns and takes a timeout" do
      stream = TestGRPC.build_stream()

      TestGRPC.interceptor_next(pid: self()).(%HelloRequest{name: "Ada"}, stream)

      TestGRPC.assert_receive_interceptor_call(%HelloRequest{name: name}, %GRPC.Server.Stream{} = recorded, 10)
      assert name == "Ada"
      assert recorded == stream
    end

    test "fails the test when it exits if a call from a callback built in another process was never asserted" do
      test_pid = self()

      Task.await(
        Task.async(fn -> TestGRPC.interceptor_next(pid: test_pid).(%HelloRequest{}, TestGRPC.build_stream()) end)
      )

      assert_raise ExUnit.AssertionError, ~r/TestGRPC.*interceptor_call/s, &Recorder.verify!/0
      TestGRPC.assert_receive_interceptor_call(_request, _stream)
    end

    test "fails the test when it exits if the call was never asserted" do
      TestGRPC.interceptor_next().(%HelloRequest{}, TestGRPC.build_stream())

      assert_raise ExUnit.AssertionError, ~r/TestGRPC.*interceptor_call/s, &Recorder.verify!/0
      TestGRPC.assert_receive_interceptor_call(_request, _stream)
    end
  end

  describe "handle_message/3" do
    test "returns the handler result" do
      stream = TestGRPC.build_stream()

      result = TestGRPC.handle_message(Handler, %HelloRequest{name: "Ada"}, stream)

      assert result == :noreply
      TestGRPC.assert_receive_reply(%HelloReply{message: "Hello Ada"})
    end

    test "returns a raised GRPC.RPCError as an error tuple" do
      stream = TestGRPC.build_stream()

      result = TestGRPC.handle_message(Handler, %HelloRequest{}, stream)

      assert {:error, %GRPC.RPCError{status: 3, message: "name is required"}} = result
      Trogon.Test.assert_empty_mailbox()
    end
  end

  describe "assert_error/3" do
    @bad_request %Google.Protobuf.Any{type_url: "type.example.com/BadRequest", value: "raw"}

    test "passes when the status, message and details are equal" do
      error = %GRPC.RPCError{status: 3, message: "bad", details: [@bad_request]}

      assert TestGRPC.assert_error(error, %GRPC.RPCError{status: 3, message: "bad", details: [@bad_request]}) == :ok
    end

    test "treats missing details as none" do
      assert TestGRPC.assert_error(%GRPC.RPCError{status: 3, message: "bad"}, %GRPC.RPCError{
               status: 3,
               message: "bad",
               details: []
             }) == :ok
    end

    test "fails when the status differs" do
      assert_raise ExUnit.AssertionError, fn ->
        TestGRPC.assert_error(%GRPC.RPCError{status: 3, message: "bad"}, %GRPC.RPCError{status: 5, message: "bad"})
      end
    end

    test "fails when the message differs" do
      assert_raise ExUnit.AssertionError, fn ->
        TestGRPC.assert_error(%GRPC.RPCError{status: 3, message: "bad"}, %GRPC.RPCError{status: 3, message: "worse"})
      end
    end

    test "fails when the details differ" do
      assert_raise ExUnit.AssertionError, fn ->
        TestGRPC.assert_error(
          %GRPC.RPCError{status: 3, message: "bad", details: [@bad_request]},
          %GRPC.RPCError{status: 3, message: "bad", details: [:other]}
        )
      end
    end

    test "unpacks a detail with :unpack" do
      unpack = fn %Google.Protobuf.Any{value: value} -> {:ok, {:decoded, value}} end
      error = %GRPC.RPCError{status: 3, message: "bad", details: [@bad_request]}
      expected = %GRPC.RPCError{status: 3, message: "bad", details: [{:decoded, "raw"}]}

      assert TestGRPC.assert_error(error, expected, unpack: unpack) == :ok
    end

    test "keeps a detail :unpack cannot unpack" do
      unpack = fn _any -> {:error, :unknown_type} end
      error = %GRPC.RPCError{status: 3, message: "bad", details: [@bad_request]}

      assert TestGRPC.assert_error(error, %{error | details: [@bad_request]}, unpack: unpack) == :ok
    end
  end

  describe "expect_client_call/1" do
    test "returns the expected value and records the request" do
      TestGRPC.expect_client_call(operation: {Stub, :say_hello}, returns: {:ok, %HelloReply{message: "Hi"}})

      result = say_hello("Ada")

      assert result == {:ok, %HelloReply{message: "Hi"}}
      TestGRPC.assert_received_client_call(Stub, :say_hello, %HelloRequest{name: "Ada"})
      Trogon.Test.assert_empty_mailbox()
    end

    test "covers as many calls as times" do
      TestGRPC.expect_client_call(operation: {Stub, :say_hello}, returns: {:ok, %HelloReply{}}, times: 2)

      say_hello("Ada")
      say_hello("Grace")

      TestGRPC.assert_received_client_call(Stub, :say_hello, %HelloRequest{name: "Ada"})
      TestGRPC.assert_received_client_call(Stub, :say_hello, %HelloRequest{name: "Grace"})
    end

    test "asserts any request when no pattern is given" do
      TestGRPC.expect_client_call(operation: {Stub, :say_hello}, returns: {:ok, %HelloReply{}})

      say_hello("Ada")

      TestGRPC.assert_received_client_call(Stub, :say_hello)
    end

    test "binds the variables of the request pattern" do
      TestGRPC.expect_client_call(operation: {Stub, :say_hello}, returns: {:ok, %HelloReply{}})

      say_hello("Ada")

      TestGRPC.assert_received_client_call(Stub, :say_hello, %HelloRequest{name: name})
      assert name == "Ada"
    end

    test "fails the test when it exits if the call was never asserted" do
      TestGRPC.expect_client_call(operation: {Stub, :say_hello}, returns: {:ok, %HelloReply{}})
      say_hello("Ada")

      assert_raise ExUnit.AssertionError, ~r/TestGRPC.*client_call/s, &Recorder.verify!/0
      TestGRPC.assert_received_client_call(Stub, :say_hello)
    end

    test "requires :returns" do
      assert_raise KeyError, fn -> TestGRPC.expect_client_call(operation: {Stub, :say_hello}) end
    end

    test "requires :operation" do
      assert_raise KeyError, fn -> TestGRPC.expect_client_call(returns: :ok) end
    end

    test "rejects an operation that is not a module and function" do
      assert_raise ArgumentError, ~r/expected :operation to be \{Module, :function\}/, fn ->
        TestGRPC.expect_client_call(operation: Stub, returns: :ok)
      end
    end

    test "rejects a times that is not a non-negative integer" do
      assert_raise ArgumentError, ~r/expected :times to be a non-negative integer/, fn ->
        TestGRPC.expect_client_call(operation: {Stub, :say_hello}, returns: :ok, times: -1)
      end
    end
  end

  defp say_hello(name) do
    {:ok, channel} = GRPC.Stub.connect("localhost:50051", adapter: MockGRPC.Adapter)
    Stub.say_hello(channel, %HelloRequest{name: name})
  end
end
