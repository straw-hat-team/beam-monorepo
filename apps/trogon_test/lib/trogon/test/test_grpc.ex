if Code.ensure_loaded?(GRPC.Server.Stream) and Code.ensure_loaded?(MockGRPC) do
  defmodule Trogon.Test.TestGRPC do
    @moduledoc """
    Helpers to test gRPC servers and clients: a fake server stream that
    captures replies, an interceptor callback, a handler call that turns a
    raised `GRPC.RPCError` into a value, and expectations for client stub calls.

    Available when the project depends on `:grpc`, `:grpc_server` and
    `:mock_grpc`.

    ## Test a server handler

    `build_stream/1` returns a `GRPC.Server.Stream` that sends nothing over the
    wire. Each reply the handler sends with `GRPC.Server.send_reply/2` is
    recorded in the mailbox of the test that built the stream, for
    `assert_receive_reply/2`:

        use Trogon.Test

        test "greets the caller" do
          stream = TestGRPC.build_stream()

          assert :noreply = TestGRPC.handle_message(MyApp.Greeter.Server, %HelloRequest{name: "Ada"}, stream)

          TestGRPC.assert_receive_reply(%HelloReply{message: "Hello Ada"})
          Trogon.Test.assert_empty_mailbox()
        end

        test "rejects an empty name" do
          stream = TestGRPC.build_stream()

          assert {:error, error} = TestGRPC.handle_message(MyApp.Greeter.Server, %HelloRequest{}, stream)

          TestGRPC.assert_error(error, %GRPC.RPCError{status: GRPC.Status.invalid_argument(), message: "name is required"})
        end

    `build_stream/1` takes:

      * `:pid` - the process that receives the recorded replies. Defaults to
        the calling process.
      * `:grpc_type` - the RPC type of the stream. Defaults to `:unary`.
      * `:http_request_headers` - the request headers. Defaults to `%{}`.
      * `:local` - the stream's `:local` field. Defaults to `nil`.
      * `:payload` - the stream's `:payload` field. Defaults to `nil`.

    ## Test an interceptor

    `interceptor_next/1` returns the `next` callback an interceptor calls. It
    records the request and the stream the interceptor passed on, and returns
    `:ok`:

        assert :ok = MyApp.AuthInterceptor.call(request, stream, TestGRPC.interceptor_next(), [])

        TestGRPC.assert_receive_interceptor_call(^request, intercepted_stream)

    ## Test a client

    Connect the client with `MockGRPC.Adapter` in the test
    environment, add `use MockGRPC` to the test, and expect the stub calls the
    code under test makes:

        use MockGRPC
        use Trogon.Test

        test "asks the server for a greeting" do
          TestGRPC.expect_client_call(
            operation: {MyApp.Greeter.Stub, :say_hello},
            returns: {:ok, %HelloReply{message: "Hello Ada"}}
          )

          assert {:ok, "Hello Ada"} = MyApp.Greeting.fetch("Ada")

          TestGRPC.assert_received_client_call(MyApp.Greeter.Stub, :say_hello, %HelloRequest{name: "Ada"})
        end

    `expect_client_call/1` takes:

      * `:operation` - the stub function to expect, as `{StubModule, :function}`.
        Required.
      * `:returns` - what every expected call returns. Required.
      * `:times` - how many calls the expectation covers. Defaults to `1`.

    Every reply, interceptor call and client call is recorded in the mailbox of
    the test that set it up, and `use Trogon.Test` fails the test when it exits
    if one was never asserted. `MockGRPC` fails a test that leaves an expected
    client call unmade.
    """

    require ExUnit.Assertions

    alias Trogon.Test.Expectation
    alias Trogon.Test.Recorder

    @typedoc "A `GRPC.Server.Stream`, which grpc does not define a type for."
    @type stream :: %GRPC.Server.Stream{}

    @typedoc "A `GRPC.RPCError`, which grpc does not define a type for."
    @type rpc_error :: %GRPC.RPCError{}

    @typedoc "Options `build_stream/1` takes."
    @type stream_opts :: [
            pid: pid(),
            grpc_type: atom(),
            http_request_headers: map(),
            local: term(),
            payload: term()
          ]

    @typedoc "Options `interceptor_next/1` takes."
    @type interceptor_opts :: [pid: pid()]

    @typedoc "Options `expect_client_call/1` takes."
    @type client_call_opts :: [
            operation: {module(), atom()},
            returns: term(),
            times: non_neg_integer()
          ]

    @typedoc "Options `assert_error/3` takes."
    @type assert_error_opts :: [unpack: (Google.Protobuf.Any.t() -> {:ok, term()} | {:error, term()})]

    @doc """
    Builds a `GRPC.Server.Stream` that records each reply sent through
    `GRPC.Server.send_reply/2` and sends nothing over the wire.
    """
    @spec build_stream(stream_opts()) :: stream()
    def build_stream(opts \\ []) do
      pid = Keyword.get(opts, :pid, self())
      recorder = recorder(pid)

      %GRPC.Server.Stream{
        grpc_type: Keyword.get(opts, :grpc_type, :unary),
        payload: Keyword.get(opts, :payload),
        http_request_headers: Keyword.get(opts, :http_request_headers, %{}),
        local: Keyword.get(opts, :local),
        __interface__: %{
          send_reply: fn stream, reply, _opts ->
            Expectation.record(recorder, __MODULE__, {:send_reply, [reply]}, stream)
          end
        }
      }
    end

    @doc """
    Returns the `next` callback of a gRPC interceptor, recording the request and
    the stream it was given and returning `:ok`.
    """
    @spec interceptor_next(interceptor_opts()) :: (term(), stream() -> :ok)
    def interceptor_next(opts \\ []) do
      recorder = recorder(Keyword.get(opts, :pid, self()))

      fn request, stream ->
        Expectation.record(recorder, __MODULE__, {:interceptor_call, [request, stream]}, :ok)
      end
    end

    @doc """
    Calls `handler.handle_message/2`, returning its result, or `{:error, error}`
    when it raises a `GRPC.RPCError`.
    """
    @spec handle_message(module(), struct(), stream()) :: term() | {:error, rpc_error()}
    def handle_message(handler, request, %GRPC.Server.Stream{} = stream)
        when is_atom(handler) and is_struct(request) do
      handler.handle_message(request, stream)
    rescue
      error in GRPC.RPCError -> {:error, error}
    end

    @doc """
    Asserts `error` has the status, message and details of `expected`.

    A detail that is a `Google.Protobuf.Any` stays as it is, unless `:unpack` is
    given. It takes the `Google.Protobuf.Any` and returns `{:ok, decoded}` or
    `{:error, reason}`, and a detail it cannot unpack stays as it is.

        TestGRPC.assert_error(error, expected, unpack: &MyApp.TypeProvider.unpack/1)
    """
    @spec assert_error(rpc_error(), rpc_error(), assert_error_opts()) :: :ok
    def assert_error(%GRPC.RPCError{} = error, %GRPC.RPCError{} = expected, opts \\ []) do
      unpack = Keyword.get(opts, :unpack, &{:ok, &1})

      ExUnit.Assertions.assert(error.status == expected.status)
      ExUnit.Assertions.assert(error.message == expected.message)
      ExUnit.Assertions.assert(Enum.map(error.details || [], &unpack_detail(&1, unpack)) == (expected.details || []))
      :ok
    end

    @doc """
    Expects `opts[:operation]`, a stub function, `:times` times, returning
    `opts[:returns]`.

    Installs the expectation with `MockGRPC.expect/2`, so the test needs
    `use MockGRPC`.
    """
    @spec expect_client_call(client_call_opts()) :: :ok
    def expect_client_call(opts) do
      recorder = Recorder.new()
      {stub_module, function} = operation!(opts)
      returns = Expectation.returns!(opts)
      times = times!(opts)
      stub_fun = Function.capture(stub_module, function, 2)

      for _ <- 1..times//1 do
        MockGRPC.expect(stub_fun, fn request ->
          Expectation.record(recorder, __MODULE__, {:client_call, [stub_module, function, request]}, returns)
        end)
      end

      :ok
    end

    @doc """
    Asserts a reply matching `pattern` was sent to a stream from `build_stream/1`
    within the `assert_receive` timeout, and binds the variables in it.
    """
    defmacro assert_receive_reply(pattern) do
      quote do
        Recorder.asserted(
          ExUnit.Assertions.assert_receive({Trogon.Test, {Trogon.Test.TestGRPC, {:send_reply, [unquote(pattern)]}}})
        )
      end
    end

    @doc """
    Asserts a reply matching `pattern` was sent to a stream from `build_stream/1`
    within `timeout`.
    """
    defmacro assert_receive_reply(pattern, timeout) do
      quote do
        Recorder.asserted(
          ExUnit.Assertions.assert_receive(
            {Trogon.Test, {Trogon.Test.TestGRPC, {:send_reply, [unquote(pattern)]}}},
            unquote(timeout)
          )
        )
      end
    end

    @doc """
    Asserts an `interceptor_next/1` callback was called with a request and a
    stream matching the patterns within the `assert_receive` timeout.
    """
    defmacro assert_receive_interceptor_call(request_pattern, stream_pattern) do
      quote do
        Recorder.asserted(
          ExUnit.Assertions.assert_receive(
            {Trogon.Test,
             {Trogon.Test.TestGRPC, {:interceptor_call, [unquote(request_pattern), unquote(stream_pattern)]}}}
          )
        )
      end
    end

    @doc """
    Asserts an `interceptor_next/1` callback was called with a request and a
    stream matching the patterns within `timeout`.
    """
    defmacro assert_receive_interceptor_call(request_pattern, stream_pattern, timeout) do
      quote do
        Recorder.asserted(
          ExUnit.Assertions.assert_receive(
            {Trogon.Test,
             {Trogon.Test.TestGRPC, {:interceptor_call, [unquote(request_pattern), unquote(stream_pattern)]}}},
            unquote(timeout)
          )
        )
      end
    end

    @doc """
    Asserts an expected `function` call on `stub_module` was given a request
    matching `request_pattern`, any request by default.
    """
    defmacro assert_received_client_call(stub_module, function, request_pattern \\ quote(do: _)) do
      call = quote do: [unquote(stub_module), unquote(function), unquote(request_pattern)]

      quote do
        Recorder.asserted(
          ExUnit.Assertions.assert_received({Trogon.Test, {Trogon.Test.TestGRPC, {:client_call, unquote(call)}}})
        )
      end
    end

    defp recorder(pid), do: %{Recorder.new() | owner: pid}

    defp unpack_detail(%Google.Protobuf.Any{} = any, unpack) do
      case unpack.(any) do
        {:ok, decoded} -> decoded
        {:error, _reason} -> any
      end
    end

    defp unpack_detail(detail, _unpack), do: detail

    defp operation!(opts) do
      case Keyword.fetch!(opts, :operation) do
        {module, function} = operation when is_atom(module) and is_atom(function) ->
          operation

        other ->
          raise ArgumentError, "expected :operation to be {Module, :function}, got: #{inspect(other)}"
      end
    end

    defp times!(opts) do
      case Expectation.times(opts) do
        times when is_integer(times) and times >= 0 -> times
        other -> raise ArgumentError, "expected :times to be a non-negative integer, got: #{inspect(other)}"
      end
    end
  end
end
