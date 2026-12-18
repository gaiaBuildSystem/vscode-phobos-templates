#!/usr/bin/env node

import { DeviceDetection } from "apollox";
import { writeFile } from "fs/promises";

const SCAN_FILE = `${process.env.HOME}/.phobos-dev/scan.json`;

// PhobOS in a browser tab can't broadcast, so its web server lists the tabs
// at <server>/aqui (only the ones opened from this machine's address).
// PHOBOS_WEB_URL picks the server (a URL, or a host name taken as https);
// PHOBOS_WEB_URL=0 turns it off
const WEB_SERVER = process.env.PHOBOS_WEB_URL ?? "https://phobos.dev.br:9292";
const SCAN_MS = 30000;

// devices found so far, so the user can stop the scan at any time and still
// get what was already listed
const found = [];
let finishing = false;

async function finish(nets) {
    if (finishing) return;
    finishing = true;

    if (process.stdin.isTTY) {
        process.stdin.setRawMode(false);
    }
    process.stdin.pause();

    // erase the live device list printed below the animation line, the final
    // list is printed by zygote from the scan.json. Done here so it is ordered
    // after our own writes (the parent's clear may race with them)
    process.stdout.write("\r\x1b[J");

    // save the nets as json at the /home/user/.phobos-dev/scan.json
    await writeFile(SCAN_FILE, JSON.stringify(nets, null, 2));

    // the discovery sockets/timers may still be alive if the user stopped it
    process.exit(0);
}

function listenForStop() {
    if (process.stdin.isTTY) {
        // raw mode: read single keys and also receive Ctrl+C as a key instead
        // of a SIGINT (that would also hit the parent xonsh and abort it)
        process.stdin.setRawMode(true);
        process.stdin.resume();
        process.stdin.on("data", (key) => {
            const k = key.toString();
            // Enter, q/Q, Esc or Ctrl+C stop the scan
            if (k === "\r" || k === "\n" || k === "q" || k === "Q" ||
                k === "\x1b" || k === "\x03") {
                finish(found);
            }
        });
    } else {
        process.on("SIGINT", () => finish(found));
    }
}

async function main() {
    var ix = 0;
    // disable console.log
    const _clTmp = console.log;
    console.log = function() {};

    listenForStop();

    // show the devices found in async mode, from the LAN broadcasts and from
    // the web server at once; a device is its address and ssh port (the
    // browser tabs of one server share the address)
    const onFound = (dev) => {
        if (found.some((d) => d.Ip === dev.Ip && d.SshPort === dev.SshPort)) return;
        found.push(dev);

        // the wait animation keeps redrawing the line where the cursor is,
        // so walk down below the devices already listed, print the new one
        // and walk back up, keeping the animation pinned on its line.
        // \n (instead of cursor down) is used so the terminal scrolls if needed
        const down = ix + 1;
        process.stdout.write(
            `${"\n".repeat(down)}\r\x1b[2K\t\t ${ix} ➡️  ${dev.Description}\x1b[${down}A\r`
        );
        ix++;
    };

    // a failure of one side must not lose the other side's devices
    await Promise.all([
        DeviceDetection.GetPhobOSDevices(onFound, SCAN_MS).catch(() => []),
        WEB_SERVER === "" || WEB_SERVER === "0"
            ? []
            : DeviceDetection.GetPhobOSWebDevices(WEB_SERVER, onFound, SCAN_MS).catch(() => [])
    ]);

    // enable console.log
    console.log = _clTmp;

    await finish(found);
}

main();
