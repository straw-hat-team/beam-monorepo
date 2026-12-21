_ = Application.stop(:opentelemetry)
Application.put_env(:opentelemetry, :traces_exporter, :none)
Application.put_env(:opentelemetry, :processors, [{:otel_simple_processor, %{}}])
{:ok, _} = Application.ensure_all_started(:opentelemetry)

ExUnit.start()
