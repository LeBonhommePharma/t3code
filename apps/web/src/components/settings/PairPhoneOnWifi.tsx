import { resolveDirectPairingUrl } from "@t3tools/client-runtime/environment-access";
import { thrownErrorMessage } from "@t3tools/client-runtime/errors";
import {
  isAtomCommandInterrupted,
  squashAtomCommandFailure,
} from "@t3tools/client-runtime/state/runtime";
import {
  AuthStandardClientScopes,
  type AuthPairingCredentialResult,
} from "@t3tools/contracts/auth";
import type { EnvironmentId } from "@t3tools/contracts/baseSchemas";
import type { AdvertisedEndpoint } from "@t3tools/contracts/remoteAccess";
import { T, useGT, useMessages } from "gt-react";
import { SmartphoneIcon } from "lucide-react";
import { useState } from "react";

import { authEnvironment } from "~/state/auth";
import { useAtomCommand } from "~/state/use-atom-command";
import { useCopyToClipboard } from "../../hooks/useCopyToClipboard";
import { Button } from "../ui/button";
import {
  Dialog,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogPanel,
  DialogPopup,
  DialogTitle,
} from "../ui/dialog";
import { QRCodeSvg } from "../ui/qr-code";
import { stackedThreadToast, toastManager } from "../ui/toast";
import { SettingsRow } from "./settingsLayout";
import { useSearchableSetting } from "./settingsSearch";

export function PairPhoneOnWifiRow({
  environmentId,
  lanEndpoint,
  managed,
  onEnableNetworkAccess,
  onPairingLinkCreated,
}: {
  readonly environmentId: EnvironmentId;
  readonly lanEndpoint: AdvertisedEndpoint | null;
  readonly managed: string | undefined;
  /** Set only while this desktop listens on itself and may be opened to the network. */
  readonly onEnableNetworkAccess: (() => void) | undefined;
  readonly onPairingLinkCreated: (created: AuthPairingCredentialResult) => void;
}) {
  const gt = useGT();
  const m = useMessages();
  const searchableSetting = useSearchableSetting();
  const createPairingCredential = useAtomCommand(authEnvironment.createPairingCredential, {
    reportFailure: false,
  });
  const [pairingUrl, setPairingUrl] = useState<string | null>(null);
  const [dialogOpen, setDialogOpen] = useState(false);
  const [isCreating, setIsCreating] = useState(false);
  const { copyToClipboard, isCopied } = useCopyToClipboard<void>({
    onError: (error) => {
      toastManager.add(
        stackedThreadToast({
          type: "error",
          title: gt`Could not copy pairing URL`,
          description: thrownErrorMessage(error, m) ?? error.message,
        }),
      );
    },
  });

  const handleShowQr = async (endpoint: AdvertisedEndpoint) => {
    setIsCreating(true);
    const result = await createPairingCredential({
      environmentId,
      input: { label: gt`Phone`, scopes: [...AuthStandardClientScopes] },
    });
    setIsCreating(false);
    if (result._tag === "Success") {
      onPairingLinkCreated(result.value);
      setPairingUrl(resolveDirectPairingUrl(endpoint.httpBaseUrl, result.value.credential));
      setDialogOpen(true);
    } else if (!isAtomCommandInterrupted(result)) {
      toastManager.add(
        stackedThreadToast({
          type: "error",
          title: gt`Could not create pairing URL`,
          description:
            thrownErrorMessage(squashAtomCommandFailure(result), m) ??
            gt`Failed to create pairing URL.`,
        }),
      );
    }
  };

  return (
    <>
      <SettingsRow
        {...searchableSetting("pair-phone")}
        managed={managed}
        description={
          lanEndpoint
            ? gt`Scan from a phone on the same Wi-Fi. It connects to ${{ url: lanEndpoint.httpBaseUrl }}.`
            : onEnableNetworkAccess
              ? gt`This computer only listens on itself. Turn on Wi-Fi pairing, then scan the QR code with your phone.`
              : gt`No local network address yet. Connect this computer to Wi-Fi or Ethernet.`
        }
        control={
          !lanEndpoint && onEnableNetworkAccess ? (
            <Button size="sm" onClick={onEnableNetworkAccess}>
              <SmartphoneIcon className="size-3.5" />
              <T>Turn on Wi-Fi pairing</T>
            </Button>
          ) : (
            <Button
              size="sm"
              disabled={!lanEndpoint || isCreating}
              onClick={() => {
                if (lanEndpoint) void handleShowQr(lanEndpoint);
              }}
            >
              <SmartphoneIcon className="size-3.5" />
              {isCreating ? gt`Creating…` : gt`Show QR code`}
            </Button>
          )
        }
      />
      <Dialog open={dialogOpen && pairingUrl !== null} onOpenChange={setDialogOpen}>
        <DialogPopup className="max-w-sm">
          <DialogHeader>
            <DialogTitle>{searchableSetting("pair-phone").title}</DialogTitle>
            <DialogDescription>
              {gt`On the phone, open ${{ app: "T3 Code" }} → Add environment → Scan QR code. Stay on this Wi-Fi.`}
            </DialogDescription>
          </DialogHeader>
          {pairingUrl ? (
            <DialogPanel>
              <div className="mx-auto w-fit rounded-xl bg-white p-3">
                <QRCodeSvg
                  value={pairingUrl}
                  size={220}
                  level="M"
                  marginSize={1}
                  title={gt`Pairing link. Scan to open on another device`}
                />
              </div>
              <p
                data-broadcast-private
                className="w-full break-all text-center text-xs text-muted-foreground"
              >
                {pairingUrl}
              </p>
            </DialogPanel>
          ) : null}
          <DialogFooter variant="bare">
            <Button
              variant="outline"
              onClick={() => {
                if (pairingUrl) copyToClipboard(pairingUrl);
              }}
            >
              {isCopied ? gt`Copied` : gt`Copy link`}
            </Button>
            <Button onClick={() => setDialogOpen(false)}>
              <T>Done</T>
            </Button>
          </DialogFooter>
        </DialogPopup>
      </Dialog>
    </>
  );
}
