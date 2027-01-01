import { EnvironmentAuthInvalidError } from "@t3tools/contracts/environmentHttp";
import { RelayEnvironmentConnectNotAuthorizedError } from "@t3tools/contracts/relay";
import { describe, expect, it } from "@effect/vitest";

import {
  isHostCredentialRefusal,
  mapManagedRelayError,
  mapRemoteDpopEnvironmentError,
  mapRemoteEnvironmentError,
} from "./errors.ts";
import { loopbackPairingBlock } from "./lanPairingErrors.ts";
import { RemoteEnvironmentAuthFetchError, RemoteEnvironmentAuthTimeoutError } from "../rpc/http.ts";
import { ManagedRelayRequestFailedError } from "../relay/managedRelay.ts";

describe("mapManagedRelayError", () => {
  it("retries a tunnel that is still being set up, and blocks other refusals", () => {
    const mapConnectRefusal = (reason: RelayEnvironmentConnectNotAuthorizedError["reason"]) => {
      const relayError = new RelayEnvironmentConnectNotAuthorizedError({
        code: "environment_connect_not_authorized",
        reason,
        traceId: "trace-connect-refused",
      });
      return mapManagedRelayError(
        new ManagedRelayRequestFailedError({
          action: "connect relay environment",
          cause: relayError,
          relayError,
        }),
      );
    };

    expect(mapConnectRefusal("managed_endpoint_allocation_not_ready")).toMatchObject({
      _tag: "ConnectionTransientError",
      reason: "endpoint-unavailable",
      detail: "The environment's T3 Connect tunnel is still being set up.",
      traceId: "trace-connect-refused",
    });
    expect(mapConnectRefusal("endpoint_provider_not_managed")).toMatchObject({
      _tag: "ConnectionBlockedError",
      reason: "permission",
      detail: expect.stringContaining("turn T3 Connect on"),
    });
    expect(mapConnectRefusal(undefined)).toMatchObject({
      _tag: "ConnectionBlockedError",
      reason: "permission",
    });
  });
});

describe("mapRemoteEnvironmentError / mapRemoteDpopEnvironmentError", () => {
  it("maps expired and revoked sessions without adding a clock-skew hint", () => {
    const expired = new EnvironmentAuthInvalidError({
      code: "auth_invalid",
      reason: "invalid_credential",
      credentialFailureReason: "session_expired",
      traceId: "trace-expired",
    });
    const mappedDirect = mapRemoteEnvironmentError(expired, "direct");
    expect(mappedDirect).toMatchObject({
      _tag: "ConnectionBlockedError",
      reason: "authentication",
      failureCause: "session_expired",
      detail: "The environment session has expired.",
      hop: "server",
      via: "direct",
    });
    expect(isHostCredentialRefusal(mappedDirect)).toBe(true);

    const mappedDpop = mapRemoteDpopEnvironmentError(expired, "direct");
    expect(mappedDpop).toMatchObject({
      _tag: "ConnectionBlockedError",
      reason: "authentication",
      failureCause: "session_expired",
      detail: "The environment session has expired.",
    });
    expect(mappedDpop.detail).not.toContain("clock skew");

    const revoked = mapRemoteDpopEnvironmentError(
      new EnvironmentAuthInvalidError({
        code: "auth_invalid",
        reason: "invalid_credential",
        credentialFailureReason: "session_revoked",
        traceId: "trace-revoked",
      }),
      "direct",
    );
    expect(revoked).toMatchObject({
      _tag: "ConnectionBlockedError",
      reason: "authentication",
      failureCause: "session_revoked",
      detail: "The environment session was revoked.",
    });
    expect(isHostCredentialRefusal(revoked)).toBe(true);
  });

  it("maps missing credentials and non-clock DPoP proof failures to distinct causes", () => {
    expect(
      mapRemoteEnvironmentError(
        new EnvironmentAuthInvalidError({
          code: "auth_invalid",
          reason: "missing_credential",
          traceId: "trace-missing",
        }),
        "direct",
      ),
    ).toMatchObject({
      _tag: "ConnectionBlockedError",
      reason: "authentication",
      failureCause: "missing_credential",
      detail: "The environment did not receive credentials for this request.",
    });

    expect(
      mapRemoteDpopEnvironmentError(
        new EnvironmentAuthInvalidError({
          code: "auth_invalid",
          reason: "invalid_credential",
          dpopFailureReason: "request_mismatch",
          traceId: "trace-dpop",
        }),
        "direct",
      ),
    ).toMatchObject({
      _tag: "ConnectionBlockedError",
      reason: "authentication",
      failureCause: "dpop_proof_rejected",
    });
  });
});

describe("mapRemoteEnvironmentError LAN pairing", () => {
  it("explains connection refused as a blocked port or local-only server", () => {
    const mapped = mapRemoteEnvironmentError(
      new RemoteEnvironmentAuthFetchError({
        message: "Failed to fetch remote environment endpoint http://192.168.1.9:3773/.",
        cause: new Error("connect ECONNREFUSED 192.168.1.9:3773"),
      }),
    );
    expect(mapped).toMatchObject({
      _tag: "ConnectionTransientError",
      reason: "network",
    });
    expect(mapped.message).toContain("Nothing is accepting connections on 192.168.1.9");
    expect(mapped.message).toContain("Network access");
  });

  it("explains a timeout as the wrong Wi-Fi or a blocked port", () => {
    const mapped = mapRemoteEnvironmentError(
      new RemoteEnvironmentAuthTimeoutError({
        requestUrl: "http://192.168.1.9:3773/",
        timeoutMs: 10_000,
      }),
    );
    expect(mapped.reason).toBe("timeout");
    expect(mapped.message).toContain("Timed out reaching 192.168.1.9");
    expect(mapped.message).toContain("wrong Wi-Fi");
  });

  it.each(["http://127.0.0.1:3773/", "https://host.tail.ts.net/", "https://t3.example.com/"])(
    "keeps the original error for %s, which no Wi-Fi change can fix",
    (url) => {
      const message = `Failed to fetch remote environment endpoint ${url}.`;
      const error = new RemoteEnvironmentAuthFetchError({
        message,
        cause: new TypeError("Failed to fetch"),
      });
      expect(mapRemoteEnvironmentError(error).message).toBe(message);
    },
  );
});

describe("loopbackPairingBlock", () => {
  const phone = { deviceType: "mobile", surface: "mobile" } as const;

  it("stops a phone from dialing its own localhost", () => {
    const blocked = loopbackPairingBlock("http://127.0.0.1:3773/", phone);
    expect(blocked).toMatchObject({ _tag: "ConnectionBlockedError", reason: "configuration" });
    expect(blocked?.message).toContain("LAN address");
  });

  it("lets a phone pair over the LAN and a desktop pair with itself", () => {
    expect(loopbackPairingBlock("http://192.168.1.9:3773/", phone)).toBeNull();
    expect(loopbackPairingBlock("http://127.0.0.1:3773/", { deviceType: "desktop" })).toBeNull();
  });
});
