# ``UlakCore``

Define typed requests in feature targets and inject a client from the app or a test.

## Overview

Start with <doc:HandlingServiceResponses> when services behind the same gateway return different JSON shapes. Each ``Endpoint`` describes a request and its result. Pass the endpoint to an ``HTTPClient`` to execute it.

## Topics

### Feature guides

- <doc:HandlingServiceResponses>
- <doc:ConnectivityAndCancellation>
- <doc:TransferringFiles>

### Building requests

- ``HTTPClient``
- ``Endpoint``
- ``EndpointGroup``
- ``Service``
- ``RequestOptions``
- ``HTTPMethod``
- ``QueryValue``
- ``RequestBody``

### Processing responses

- ``ResponseRules``
- ``HTTPResponse``
- ``EmptyResponse``
- ``UlakError``

### Authentication and trust

- ``Authentication``
- ``Tokens``
- ``TokenStorage``
- ``Authenticator``
- ``AuthMode``
- ``AuthStrategy``
- ``CertificatePins``

### Connectivity, retries, and caching

- ``ConnectivityMonitoring``
- ``ConnectivityStatus``
- ``ConnectivityPolicy``
- ``ConnectivityFailure``
- ``RetryPolicy``
- ``RetryContext``
- ``CachePolicy``
- ``CacheCapacity``

### Foreground transfers

- ``Part``
- ``TransferProgress``
- ``DownloadEndpoint``

### Interception and observation

- ``RequestInterceptor``
- ``ResponseInterceptor``
- ``Observer``
- ``RequestEvent``
- ``ClosureRequestInterceptor``
- ``ClosureResponseInterceptor``
- ``ClosureObserver``
