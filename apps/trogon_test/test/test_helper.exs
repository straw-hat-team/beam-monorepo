_ = Application.stop(:opentelemetry)
Application.put_env(:opentelemetry, :traces_exporter, :none)
Application.put_env(:opentelemetry, :processors, [{Trogon.Test.TestOpenTelemetry.SpanProcessor, %{}}])
{:ok, _} = Application.ensure_all_started(:opentelemetry)

ExUnit.start()
