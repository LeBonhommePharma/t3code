# Pair a phone on Wi-Fi

Three steps. Same network. Scan a QR code. You do not need Tailscale for this.

## 1. Same Wi-Fi

Join the phone to the same Wi-Fi as the computer. Guest and IoT networks often block phones from reaching other devices; use the main network.

## 2. Show the QR code on the computer

Open **Settings → Sharing & access → Pair phone on Wi-Fi**.

If this computer only listens on itself, choose **Turn on Wi-Fi pairing** first. Then choose **Show QR code**.

On a command-line server started with `t3 serve --lan` or `t3 up --lan`, run `t3 pair --lan`. That command refuses a localhost link instead of showing a QR code the phone cannot use.

## 3. Scan on the phone

In the T3 Code app, add an environment and choose **Scan QR code**. Do not type `127.0.0.1`. That is the phone itself.

## If pairing fails

- **The QR code is localhost or 127.0.0.1.** The phone would dial itself. Turn on Wi-Fi pairing on the computer and scan again.
- **Nothing is accepting connections.** The server is not accepting network connections, or the port is blocked. Turn on Wi-Fi pairing or allow the port through the firewall.
- **Timed out or could not reach.** The phone is on a different network, a guest Wi-Fi, or a VLAN that isolates clients. Move to the computer's network, or use Tailscale or T3 Connect from [remote access](./remote-access.md).

Links created in Settings can only be copied from the client that created them while that page stays open. If you leave or reload, create another link.
