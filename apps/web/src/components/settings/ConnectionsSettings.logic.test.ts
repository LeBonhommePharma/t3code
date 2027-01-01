import type { DesktopUpdateState } from "@t3tools/contracts/ipc";
import type { AdvertisedEndpoint } from "@t3tools/contracts/remoteAccess";
import { describe, expect, it } from "vite-plus/test";
import {
  isServerNetworkAccessible,
  resolveLocalVersionStatusLabel,
  selectLanPairingEndpoint,
} from "./ConnectionsSettings.logic";

describe("isServerNetworkAccessible", () => {
  const served = [{ kind: "tailnet", httpBaseUrl: "https://host.example.ts.net:8443/" }] as const;
  it.each([
    { authPolicy: "remote-reachable", directEndpoints: undefined, expected: true },
    { authPolicy: "loopback-browser", directEndpoints: undefined, expected: false },
    { authPolicy: "loopback-browser", directEndpoints: served, expected: true },
  ] as const)("$authPolicy with $directEndpoints.length endpoints", (row) => {
    expect(isServerNetworkAccessible(row)).toBe(row.expected);
  });
});

describe("resolveLocalVersionStatusLabel", () => {
  const baseState: DesktopUpdateState = {
    enabled: true,
    channel: "latest",
    status: "up-to-date",
    currentVersion: "0.1.16",
    hostArch: "arm64",
    appArch: "arm64",
    runningUnderArm64Translation: false,
    availableVersion: null,
    downloadedVersion: null,
    downloadPercent: null,
    checkedAt: "2026-12-17T00:00:00.000Z",
    message: null,
    errorContext: null,
    canRetry: false,
    releaseNotes: [],
    omittedReleaseCount: 0,
  };

  it.each([
    { errorContext: "check", availableVersion: null, expected: "Could not check for updates" },
    { errorContext: "download", availableVersion: null, expected: "Update failed" },
    { errorContext: "download", availableVersion: "0.1.17", expected: "Update 0.1.17 available" },
  ] as const)("labels a failed $errorContext with $availableVersion", (row) => {
    expect(
      resolveLocalVersionStatusLabel({
        ...baseState,
        status: "error",
        errorContext: row.errorContext,
        availableVersion: row.availableVersion,
        canRetry: row.availableVersion !== null,
      }),
    ).toBe(row.expected);
  });
});

describe("selectLanPairingEndpoint", () => {
  const lan: AdvertisedEndpoint = {
    id: "desktop-lan:http://192.168.1.42:4780",
    label: "Local network",
    provider: { id: "desktop-core", label: "Desktop", kind: "core", isAddon: false },
    httpBaseUrl: "http://192.168.1.42:4780",
    wsBaseUrl: "ws://192.168.1.42:4780",
    reachability: "lan",
    compatibility: { hostedHttpsApp: "unknown", desktopApp: "compatible" },
    source: "desktop-core",
    status: "available",
  };
  const loopback: AdvertisedEndpoint = {
    ...lan,
    id: "desktop-loopback:4780",
    reachability: "loopback",
    httpBaseUrl: "http://127.0.0.1:4780",
  };
  const tailscale: AdvertisedEndpoint = {
    ...lan,
    id: "tailscale-ip:http://100.84.12.8:4780",
    reachability: "private-network",
    httpBaseUrl: "http://100.84.12.8:4780",
  };

  it("prefers a LAN endpoint over Tailscale or loopback", () => {
    expect(selectLanPairingEndpoint([loopback, tailscale, lan])?.id).toBe(lan.id);
    expect(selectLanPairingEndpoint([loopback])).toBeNull();
  });
});
