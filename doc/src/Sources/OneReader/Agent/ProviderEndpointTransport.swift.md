# `Sources/OneReader/Agent/ProviderEndpointTransport.swift`

Owns the per-run fail-closed transport guard for native Provider HTTP/SSE
clients. Rather than swizzling `URLSessionConfiguration.default`,
`ProviderEndpointTransportLease.makeScopedSession(timeout:)` creates a dedicated
non-caching ephemeral `URLSession` configured exclusively with
`ProviderEndpointURLProtocol` and an opaque per-lease scope token header.
Ordinary Source/browser sessions and `URLSessionConfiguration.default` are never
modified or intercepted.

The model instance retains a lease mapping the opaque request token to the
profile's exact validated scheme, host, port, and base path. Requests outside
that scope or after the lease is invalidated/released fail closed via
`ProviderEndpointURLProtocol`, while each client invalidates its owned
`URLSession` in `deinit`. Allowed requests run
through a non-caching ephemeral inner session with custom protocols disabled,
and every HTTP redirect is refused for both ordinary data and streaming paths.
Completion errors are reduced to redacted runtime categories before returning
to the caller. Each lease also owns a 1 MiB per-response raw response-body
ceiling. The URL protocol counts all data callbacks, rejects an oversized
declared length before delivery, cancels cumulative HTTP/SSE overflow, and
records the observed violation for the model boundary to audit as
`response-budget`. A lease may add a separate cumulative ceiling across
requests; Provider capability probes use it so repeated individually bounded
responses cannot evade the total budget. The guard does not fetch Sources and
does not grant the Agent a general network tool.
