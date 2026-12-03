#if DEBUG
public enum NousDiagnosticProofBridge {
    public static func fetch(
        _ context: ProviderFetchContext,
        transport: any ProviderHTTPTransport) async throws -> ProviderFetchResult
    {
        try await NousAPIFetchStrategy(transport: transport).fetch(context)
    }
}
#endif
