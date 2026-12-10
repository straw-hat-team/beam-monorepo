if Code.ensure_loaded?(GRPC.Server.Stream) and Code.ensure_loaded?(MockGRPC) do
  defmodule Trogon.Test.Greeter.HelloRequest do
    @moduledoc false
    use Protobuf, syntax: :proto3

    field(:name, 1, type: :string)
  end

  defmodule Trogon.Test.Greeter.HelloReply do
    @moduledoc false
    use Protobuf, syntax: :proto3

    field(:message, 1, type: :string)
  end

  defmodule Trogon.Test.Greeter.Service do
    @moduledoc false
    use GRPC.Service, name: "trogon.test.Greeter", protoc_gen_elixir_version: "0.14.0"

    rpc(:SayHello, Trogon.Test.Greeter.HelloRequest, Trogon.Test.Greeter.HelloReply)
  end

  defmodule Trogon.Test.Greeter.Stub do
    @moduledoc false
    use GRPC.Stub, service: Trogon.Test.Greeter.Service
  end

  defmodule Trogon.Test.Greeter.Handler do
    @moduledoc false

    alias Trogon.Test.Greeter.HelloReply
    alias Trogon.Test.Greeter.HelloRequest

    def handle_message(%HelloRequest{name: ""}, _stream) do
      raise GRPC.RPCError, status: GRPC.Status.invalid_argument(), message: "name is required"
    end

    def handle_message(%HelloRequest{name: name}, stream) do
      GRPC.Server.send_reply(stream, %HelloReply{message: "Hello " <> name})
      :noreply
    end
  end
end
