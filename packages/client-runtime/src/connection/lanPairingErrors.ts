import type { AuthClientPresentationMetadata } from "@t3tools/contracts/auth";
import {
  isLocalLoopbackHost,
  isPrivateNetworkHost,
  isSharedAddressSpaceHost,
  isTailnetHost,
} from "@t3tools/shared/hostClassification";
import { msg } from "gt-i18n";
import { detailFromError, translatableDetail } from "../errors/translatable.ts";
import { ConnectionBlockedError } from "./model.ts";

/** Stops a phone from dialing itself when it is given the computer's localhost address. */
export function loopbackPairingBlock(
  httpBaseUrl: string,
  metadata: AuthClientPresentationMetadata,
): ConnectionBlockedError | null {
  const isPhone =
    metadata.surface === "mobile" ||
    metadata.deviceType === "mobile" ||
    metadata.deviceType === "tablet";
  if (!isPhone || !isLocalLoopbackHost(new URL(httpBaseUrl).hostname)) return null;
  return new ConnectionBlockedError({
    reason: "configuration",
    ...translatableDetail(
      msg(
        "This pairing link points at localhost. The phone would dial itself, not the computer. On the computer, open Settings → Pair phone on Wi-Fi so the QR code uses a LAN address like 192.168.x.x.",
      ),
    ),
    hop: "device",
  });
}

function causeText(cause: unknown): string {
  if (!(cause instanceof Error)) return String(cause);
  const nested = cause.cause === undefined ? "" : ` ${causeText(cause.cause)}`;
  return `${cause.name} ${cause.message}${nested}`;
}

/** What to check when an address on the local network does not answer; other addresses keep the error's own text. */
export function directConnectionFailureDetail(error: {
  readonly message: string;
  readonly cause?: unknown;
}) {
  const host = /https?:\/\/(\[[^\]]+\]|[^/:\s]+)/iu.exec(error.message)?.[1];
  if (
    host === undefined ||
    !isPrivateNetworkHost(host) ||
    isLocalLoopbackHost(host) ||
    isTailnetHost(host) ||
    isSharedAddressSpaceHost(host)
  ) {
    return detailFromError(error);
  }
  const text = `${error.message} ${causeText(error.cause)}`.toLowerCase();
  const mentions = (...needles: ReadonlyArray<string>) =>
    needles.some((needle) => text.includes(needle));
  if (mentions("econnrefused", "connection refused")) {
    return translatableDetail(
      msg`Nothing is accepting connections on ${{ host }}. On the computer, turn on Network access and allow the port through the firewall.`,
    );
  }
  if (mentions("enotfound", "eai_again", "err_name_not_resolved")) {
    return translatableDetail(msg`Could not resolve ${{ host }}. Check the pairing URL.`);
  }
  if (mentions("timed out", "etimedout", "timeout", "aborterror")) {
    return translatableDetail(
      msg`Timed out reaching ${{ host }}. This is usually the wrong Wi-Fi, a guest network, or a firewall blocking the port. Join the computer's network, or use Tailscale or T3 Connect.`,
    );
  }
  return translatableDetail(
    msg`Could not reach ${{ host }} from this device. Join the same Wi-Fi as the computer, not a guest network, and check that the port is not blocked. Tailscale and T3 Connect also work.`,
  );
}
