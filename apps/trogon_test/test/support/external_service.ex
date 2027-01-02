defmodule Trogon.Test.ExternalService do
  @moduledoc false

  @callback ping() :: :pong
end

Mox.defmock(Trogon.Test.MockExternalService, for: Trogon.Test.ExternalService)
