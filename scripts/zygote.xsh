#!/usr/bin/env xonsh

# Copyright (c) 2026 MicroHobby <matheus@castello.eng.br>
# Copyright (c) 2025 Toradex
# SPDX-License-Identifier: MIT

##
# This script is used to initialize the Phobos development environment.
##

# use the xonsh environment to update the OS environment
$UPDATE_OS_ENVIRON = True
# Only show the full stack trace if PDEV_DEBUG_STACK is set to true
# (the legacy TDC_DEBUG_STACK name is still honored)
_PDEV_DEBUG_STACK = str(${...}.get("PDEV_DEBUG_STACK", "false")).lower() in ("true", "1")
_TDC_DEBUG_STACK = str(${...}.get("TDC_DEBUG_STACK", "false")).lower() in ("true", "1")
$XONSH_SHOW_TRACEBACK = _PDEV_DEBUG_STACK or _TDC_DEBUG_STACK
# always return if a cmd fails
$XONSH_SUBPROC_CMD_RAISE_ERROR = True

import os
import re
import sys
import json
import subprocess
import distro
import shtab
import argparse
from torizon_templates_utils.errors import Error,Error_Out
from torizon_templates_utils.colors import Color,BgColor,print
from torizon_templates_utils.animations import run_command_with_wait_animation


_VERSION = "0.0.0"
$SCRIPT_PATH = os.path.dirname(os.path.realpath(__file__))
$TORIZON_TEMPLATES_NON_VSCODE = "true"


# make sure we have the $HOME/.phobos-dev directory
mkdir -p $HOME/.phobos-dev


def __node_scan():
    # we need to set the location because node package is installed there
    cd $SCRIPT_PATH/node
    node scanNetworkDevices.mjs


def _scan_list(args):
    if os.path.exists(f"{os.environ['HOME']}/.phobos-dev/scan.json"):
        with open(f"{os.environ['HOME']}/.phobos-dev/scan.json", "r") as f:
            nets = json.load(f)

        # aesthetic
        print("")

        _ix = 0
        for net in nets:
            # same look as the live list shown while scanning
            _desc = net.get("Description") or f"{net['Hostname']} ({net['Ip']})"

            print(f"\t\t {_ix} ➡️  {_desc}")
            _ix += 1

        # aesthetic
        print("")

        if _ix == 0:
            Error_Out(
                "❌ :: No network devices found :: ❌",
                Error.ENOFOUND
            )

    else:
        Error_Out(
            "❌ :: scan list does not exists. Did you already ran the scan command? :: ❌",
            Error.ENOFOUND
        )


def _scan(args):
    print("🔍 :: SCANNING NETWORK :: 🔍", color=Color.YELLOW)
    print("   (press ENTER, q or Ctrl+C to stop the scan)")
    run_command_with_wait_animation(__node_scan)
    _scan_list(args)


def __load_pdev_list(name):
    _path = f"{os.environ['HOME']}/.phobos-dev/{name}"

    if os.path.exists(_path):
        with open(_path, "r") as f:
            return json.load(f)

    return []


def __resolve_index(args, entries, list_func, action):
    """
    Use the index passed as argument, or list the entries and ask it
    interactively when it was not passed. Fails if out of range.
    """
    _id = getattr(args, "id", None)

    if _id is None:
        list_func(args)
        _ix = input(f"The index of the device to {action}: ").strip()

        try:
            _id = int(_ix)
        except ValueError:
            Error_Out(
                f"❌ :: Invalid device index [{_ix}] :: ❌",
                Error.EINVAL
            )

    # sanity
    if _id < 0 or _id >= len(entries):
        Error_Out(
            f"❌ :: Invalid device index [{_id}] :: ❌",
            Error.EINVAL
        )

    args.id = _id
    return _id


def _connect(args):
    nets = __load_pdev_list("scan.json")

    if len(nets) == 0:
        Error_Out(
            "❌ :: No devices in the scan list. Did you ran the scan command? :: ❌",
            Error.ENOFOUND
        )

    _id = __resolve_index(args, nets, _scan_list, "connect to")
    _ip = nets[_id]["Ip"]
    _hostname = nets[_id]["Hostname"]

    # aesthetic
    print("")
    print(f" ➡️  {_hostname} ({_ip})")
    print("")

    cd $SCRIPT_PATH
    # empty means "ask interactively" on the connect-device side,
    # only the "connect cli" subcommand passes the credentials
    xonsh ./connect-device.xsh \
        @(_id) \
        @(getattr(args, "login", None) or "") \
        @(getattr(args, "password", None) or "")
    # aesthetic
    print("")


def _new(args):
    # keep the caller working dir, used as default project path
    _caller_pwd = os.getcwd()

    try:
        cd $SCRIPT_PATH
        xonsh ./create-from-template-it.xsh @(_caller_pwd)
    except Exception as e:
        # does nothing since the error should be handled by the script
        pass

    # aesthetic
    print("")


def _new_cli(args):

    _templates = []
    with open(f"{os.environ['HOME']}/.apollox/templates.json", "r") as f:
        _templates = json.load(f)["Templates"]

    # sanity
    # check if the template exists
    _template = None
    for _t in _templates:
        if _t["folder"] == args.template:
            _template = _t
            break

    if _template is None:
        Error_Out(
            f"❌ :: Template [{args.template}] not found :: ❌",
            Error.EINVAL
        )

    # parse the --field ID=VALUE pairs
    _field_values = {}
    for _f in (args.field or []):
        if "=" not in _f:
            Error_Out(
                f"❌ :: Invalid field [{_f}], expected the ID=VALUE format :: ❌",
                Error.EINVAL
            )
        _id, _value = _f.split("=", 1)
        _field_values[_id.strip()] = _value

    # resolve and validate the template custom fields
    _template_fields = _template.get("customFields", [])
    _known_ids = [_cf["id"] for _cf in _template_fields]

    for _id in _field_values:
        if _id not in _known_ids:
            Error_Out(
                f"❌ :: Template [{args.template}] has no custom field [{_id}]. Valid fields: {', '.join(_known_ids) or 'none'} :: ❌",
                Error.EINVAL
            )

    _custom_fields = []
    for _cf in _template_fields:
        _value = _field_values.get(_cf["id"], _cf.get("default", ""))

        if not re.match(_cf.get("validRegex", "^.*$"), _value):
            Error_Out(
                f"❌ :: Custom field [{_cf['id']}] ({_cf.get('label', '')}): {_cf.get('errorMessage', 'invalid value')} :: ❌",
                Error.EINVAL
            )

        _custom_fields.append({ **_cf, "value": _value })

    # if the path is empty or "." use the current working dir
    if args.path is None or args.path.strip() in ("", "."):
        args.path = os.getcwd()
    else:
        # fix up the path to be relative to the /workspace dir
        args.path = os.path.abspath(os.path.join("/workspace", args.path))

    # check if the path already exists
    if os.path.exists(f"{args.path}/{args.name}"):
        Error_Out(
            f"❌ :: Project path [{args.path}/{args.name}] with project name [{args.name}] already exists :: ❌",
            Error.EINVAL
        )

    _custom_fields_args = []
    if len(_custom_fields) > 0:
        _custom_fields_args = ["--customFields", json.dumps(_custom_fields)]

    cd $SCRIPT_PATH
    xonsh ./create-from-template.xsh \
        @(f"{os.environ['HOME']}/.apollox/{args.template}") \
        @(args.name) \
        @(args.name) \
        @(args.container_name) \
        @(args.path) \
        @(args.template) \
        @(False) \
        @(False) \
        @(_custom_fields_args)

    # aesthetic
    print("")
    print("✅ :: PROJECT CREATED :: ✅", color=Color.GREEN)
    print("")


def _connected_remove(args):
    connects = __load_pdev_list("connected.json")

    if len(connects) == 0:
        Error_Out(
            "❌ :: No devices connected :: ❌",
            Error.ENOFOUND
        )

    __resolve_index(args, connects, _connected_list, "remove")

    _removed = connects.pop(args.id)

    with open(f"{os.environ['HOME']}/.phobos-dev/connected.json", "w") as f:
        json.dump(connects, f)

    print("🗑️  :: DEVICE REMOVED :: 🗑️")
    print(f"\t ➡️ {_removed['Hostname']} ({_removed['Ip']})")

    # if the removed device was the target, unset the target too
    _target = __get_target()

    if _target is not None and _target.get("Ip") == _removed["Ip"]:
        os.remove(f"{os.environ['HOME']}/.phobos-dev/target.json")
        print("\t 🎯 it was the target device, target unset")

    print("")


def _connected_list(args):
    print("📡 :: CONNECTED DEVICES :: 📡")
    print("")

    connects = None
    target = None

    if os.path.exists(f"{os.environ['HOME']}/.phobos-dev/connected.json"):
        with open(f"{os.environ['HOME']}/.phobos-dev/connected.json", "r") as f:
            connects = json.load(f)

    if os.path.exists(f"{os.environ['HOME']}/.phobos-dev/target.json"):
        with open(f"{os.environ['HOME']}/.phobos-dev/target.json", "r") as f:
            target = json.load(f)

    if connects is not None and len(connects) > 0:
        _id = 0

        for conn in connects:
            _ip = conn["Ip"]
            _hostname = conn["Hostname"]
            _is_target = False

            if target is not None:
                if target["Ip"] == _ip:
                    print(f"\t {_id} ✳️ {_hostname} ({_ip})", bg_color=BgColor.BRIGTH_GREEN)
                    _is_target = True

            if not _is_target:
                print(f"\t {_id} ➡️ {_hostname} ({_ip})", bg_color=BgColor.BRIGTH_BLUE)

            print(f"\t\t Machine Arch: {conn['Arch']}")
            print(f"\t\t Machine: {conn['Model']}")
            print(f"\t\t Torizon Version: {conn['Version']}")
            print(f"\t\t IP: {_ip}")
            print(f"\t\t SSH Port: {conn['SshPort']}")
            print(f"\t\t Hostname: {_hostname}")
            print(f"\t\t Username: {conn['Login']}")
            print("")

            _id += 1

    else:
        Error_Out(
            "❌ :: No devices connected :: ❌",
            Error.ENOFOUND
        )

    # aesthetic
    print("")


def _target_get(args):
    target = None

    if os.path.exists(f"{os.environ['HOME']}/.phobos-dev/target.json"):
        with open(f"{os.environ['HOME']}/.phobos-dev/target.json", "r") as f:
            target = json.load(f)

    if target is not None:
        _ip = target["Ip"]
        _hostname = target["Hostname"]

        print(f"🎯 :: TARGET DEVICE :: 🎯")
        print("")
        print(f"\t ✳️ {_hostname} ({_ip})")
        print("")

    else:
        Error_Out(
            "❌ :: No target device set :: ❌",
            Error.ENOFOUND
        )


def _target_set(args):
    connects = __load_pdev_list("connected.json")

    if len(connects) == 0:
        Error_Out(
            "❌ :: No devices connected. Impossible set device as target :: ❌",
            Error.ENOFOUND
        )

    _id = __resolve_index(args, connects, _connected_list, "set as target")
    _target = connects[_id]

    with open(f"{os.environ['HOME']}/.phobos-dev/target.json", "w") as f:
        json.dump(_target, f)

    print("🎯 :: TARGET DEVICE SET :: 🎯")
    print(f"\t ✳️ {_target['Hostname']} ({_target['Ip']})")
    print("")


def __get_target():
    target = None

    if os.path.exists(f"{os.environ['HOME']}/.phobos-dev/target.json"):
        with open(f"{os.environ['HOME']}/.phobos-dev/target.json", "r") as f:
            target = json.load(f)

    return target


def _target_console(args):
    target = __get_target()

    if target is not None:
        print(f"🖥️ :: CONNECTING TO {target['Hostname']} :: 🖥️")
        print("")

        $XONSH_SUBPROC_CMD_RAISE_ERROR = False

        sshpass \
            -p @(target['__pass__']) \
            ssh \
            -o UserKnownHostsFile=/dev/null \
            -o StrictHostKeyChecking=no \
            -p @(target['SshPort']) \
            @(target['Login'])@@(target['Ip']) @(args.cmd if "cmd" in args else "")

        $XONSH_SUBPROC_CMD_RAISE_ERROR = True

        # aesthetic
        print("")

    else:
        Error_Out(
            "❌ :: No target device set :: ❌",
            Error.ENOFOUND
        )


def _target_command(args):
    target = __get_target()

    if target is None:
        Error_Out(
            "❌ :: No target device set :: ❌",
            Error.ENOFOUND
        )

    _cmd = list(args.cmd)
    # allow the `phobos-dev target command -- <cmd>` form
    if len(_cmd) > 0 and _cmd[0] == "--":
        _cmd = _cmd[1:]

    _cmd = " ".join(_cmd).strip()

    if _cmd == "":
        Error_Out(
            "❌ :: No command to execute on the target device :: ❌",
            Error.EINVAL
        )

    $XONSH_SUBPROC_CMD_RAISE_ERROR = False

    _ret = ![sshpass \
        -p @(target['__pass__']) \
        ssh \
        -o UserKnownHostsFile=/dev/null \
        -o StrictHostKeyChecking=no \
        -o LogLevel=ERROR \
        -p @(target['SshPort']) \
        @(target['Login'])@@(target['Ip']) @(_cmd)]

    $XONSH_SUBPROC_CMD_RAISE_ERROR = True

    # propagate the exit code of the remote command
    sys.exit(_ret.returncode)


def __target_is_phobos(target):
    $XONSH_SUBPROC_CMD_RAISE_ERROR = False

    _ret = !(sshpass \
        -p @(target['__pass__']) \
        ssh \
        -o UserKnownHostsFile=/dev/null \
        -o StrictHostKeyChecking=no \
        -o LogLevel=ERROR \
        -o ConnectTimeout=10 \
        -p @(target['SshPort']) \
        @(target['Login'])@@(target['Ip']) cat /etc/os-release)
    _ret.end()

    $XONSH_SUBPROC_CMD_RAISE_ERROR = True

    if _ret.returncode != 0:
        Error_Out(
            f"❌ :: Could not read /etc/os-release from {target['Hostname']} ({target['Ip']}) :: ❌",
            Error.EFAIL
        )

    _os_release = {}
    for _line in _ret.out.splitlines():
        if "=" in _line:
            _key, _val = _line.split("=", 1)
            _os_release[_key.strip()] = _val.strip().strip('"').lower()

    # some PhobOS images ship with ID=phonos, so also check the NAME
    return (
        _os_release.get("NAME", "") == "phobos" or
        _os_release.get("ID", "") in ("phobos", "phonos")
    )


def __check_dto_supported(target):
    if __target_is_phobos(target):
        Error_Out(
            "❌ :: Device tree overlays are not supported on Torizon PhobOS targets :: ❌",
            Error.EINVAL
        )


def _target_list_builtin_dto(args):
    _target = __get_target()

    if _target == None:
        Error_Out(
            "❌ :: No target device set :: ❌",
            Error.ENOFOUND
        )
    else:
        _target_get(args)
        __check_dto_supported(_target)

        cd $SCRIPT_PATH
        xonsh ./target-list-device-tree-overlays.xsh \
            @(f"{_target['Login']}") \
            @(f"{_target['__pass__']}") \
            @(f"{_target['Ip']}")


def _target_list_applied_dto(args):
    _target = __get_target()

    if _target == None:
        Error_Out(
            "❌ :: No target device set :: ❌",
            Error.ENOFOUND
        )
    else:
        _target_get(args)
        __check_dto_supported(_target)

        cd $SCRIPT_PATH
        xonsh ./target-list-applied-device-tree-overlays.xsh \
            @(f"{_target['Login']}") \
            @(f"{_target['__pass__']}") \
            @(f"{_target['Ip']}")


def _init_workspace(args):
    xonsh @(f"{os.environ['HOME']}/.apollox/scripts/init-workspace.xsh")


def _target_reboot(args):
    target = __get_target()
    args.cmd = f"echo {target['__pass__']} | sudo -S reboot now"

    _target_console(args)


def _target_shutdown(args):
    target = __get_target()
    args.cmd = f"echo {target['__pass__']} | sudo -S shutdown now"

    _target_console(args)


def _tasks_list(args):
    if os.path.exists(f"./.vscode/tasks.json") and os.path.exists(f"./.vscode/tasks.xsh"):
        xonsh ./.vscode/tasks.xsh list
    else:
        print(f"❌ :: Current folder [{os.getcwd()}] is not a valid Torizon template :: ❌", color=Color.RED)
        Error_Out(
            f"❌ :: Current folder [{os.getcwd()}] does not ./.vscode/tasks.json or ./.vscode/tasks.xsh :: ❌",
            Error.ETOMCRUISE
        )


def _tasks_desc(args):
    if os.path.exists(f"./.vscode/tasks.json") and os.path.exists(f"./.vscode/tasks.xsh"):
        xonsh ./.vscode/tasks.xsh desc @(args.label)
    else:
        print(f"❌ :: Current folder [{os.getcwd()}] is not a valid Torizon template :: ❌", color=Color.RED)
        Error_Out(
            f"❌ :: Current folder [{os.getcwd()}] does not ./.vscode/tasks.json or ./.vscode/tasks.xsh :: ❌",
            Error.ETOMCRUISE
        )


def _tasks_run(args):
    if os.path.exists(f"./.vscode/tasks.json") and os.path.exists(f"./.vscode/tasks.xsh"):
        xonsh ./.vscode/tasks.xsh run @(args.label)
    else:
        print(f"❌ :: Current folder [{os.getcwd()}] is not a valid Torizon template :: ❌", color=Color.RED)
        Error_Out(
            f"❌ :: Current folder [{os.getcwd()}] does not ./.vscode/tasks.json or ./.vscode/tasks.xsh :: ❌",
            Error.ETOMCRUISE
        )


def _tasks_apply_dto(args):
    _target = __get_target()

    if _target == None:
        Error_Out(
            "❌ :: No target device set :: ❌",
            Error.ENOFOUND
        )
    else:
        _target_get(args)
        __check_dto_supported(_target)

        cd $SCRIPT_PATH
        xonsh ./apply-device-tree-overlay.xsh \
            @(f"{_target['Login']}") \
            @(f"{_target['__pass__']}") \
            @(f"{_target['Ip']}") \
            @(args.dto_list)


def _fetch(args):
    # first remove the folder
    if os.path.exists(f"{os.environ['HOME']}/.apollox"):
        rm -rf @(f"{os.environ['HOME']}/.apollox")

    # then clone it from scratch
    os.chdir(f"{os.environ['HOME']}")

    git clone --branch @(args.branch) @(args.url) .apollox

    if args.tag != "next":
        git checkout @(args.tag)


class PrintVersionAction(argparse.Action):
    def __call__(self, parser, namespace, values, option_string=None):
        distro_info = distro.os_release_info()

        print(
f"""
Torizon Development Environment

Version: {_VERSION}
Arch: {os.uname().machine}
Distro: {distro_info["pretty_name"]}
Kernel: {os.uname().release}

Copyrigth (c) 2025 Toradex and contributors
This product is open source licensed under the MIT License.
"""
        )
        parser.exit()


parser = argparse.ArgumentParser(description="Torizon Development Environment")
subparser = parser.add_subparsers(title="subcommands")


# ------------------------------------------------------------------------- SCAN
parser_scan = subparser.add_parser(
    "scan",
    help="Scan for network devices"
)
parser_scan.set_defaults(func=_scan)
parser_scan_sub = parser_scan.add_subparsers(title="subcommands")
parser_scan_list = parser_scan_sub.add_parser(
    "list",
    help="display the list of the network devices found in the previous scan",
)
parser_scan_list.set_defaults(func=_scan_list)
# ------------------------------------------------------------------------- SCAN


# ----------------------------------------------------------------------- TARGET
parser_target = subparser.add_parser(
    "target",
    help="Set the target device interactively"
)
parser_target.set_defaults(func=_target_set)
parser_target_sub = parser_target.add_subparsers(title="subcommands")
parser_target_list = parser_target_sub.add_parser(
    "get",
    help="Show the device set as target"
)
parser_target_list.set_defaults(func=_target_get)
parser_target_set = parser_target_sub.add_parser(
    "set",
    help="Set the target device"
)
parser_target_set.add_argument(
    "id",
    type=int,
    nargs="?",
    default=None,
    help="index of the connected device to set as target (use the 'connect list' command to get the index). " \
         "If not passed, the connected devices are listed and the index is asked interactively"
)
parser_target_set.set_defaults(func=_target_set)
parser_target_console = parser_target_sub.add_parser(
    "console",
    help="Open a remote console to the target device"
)
parser_target_console.set_defaults(func=_target_console)
parser_target_command = parser_target_sub.add_parser(
    "command",
    help="Execute a command on the target device and output the result"
)
parser_target_command.add_argument(
    "cmd",
    nargs=argparse.REMAINDER,
    help="Command (and its arguments) to execute on the target device"
)
parser_target_command.set_defaults(func=_target_command)
parser_target_reboot = parser_target_sub.add_parser(
    "reboot",
    help="Reboot the target device"
)
parser_target_reboot.set_defaults(func=_target_reboot)
parser_target_shutdown = parser_target_sub.add_parser(
    "shutdown",
    help="Shutdown the target device"
)
parser_target_shutdown.set_defaults(func=_target_shutdown)
parser_target_list_built_in = parser_target_sub.add_parser(
    "list-builtin-dto",
    help="Show a list of available pre-built overlays that can be applied to the target device"
)
parser_target_list_built_in.set_defaults(func=_target_list_builtin_dto)
parser_target_list_applied = parser_target_sub.add_parser(
    "list-applied-dto",
    help="Show a list of the overlays applied to the target device"
)
parser_target_list_applied.set_defaults(func=_target_list_applied_dto)
parser_target_apply_dto = parser_target_sub.add_parser(
    "apply-dto",
    help="Apply a list of device tree overlay to the target device"
)
parser_target_apply_dto.add_argument(
    "dto_list",
    type=str,
    help="List of device tree overlays to apply (comma separated)"
)
parser_target_apply_dto.set_defaults(func=_tasks_apply_dto)
# ----------------------------------------------------------------------- TARGET


# ---------------------------------------------------------------------- CONNECT
connect_scan = subparser.add_parser(
    "connect",
    help="Interactively connect to a network device from the previous scan"
)
connect_scan.set_defaults(func=_connect)
connect_scan_sub = connect_scan.add_subparsers(title="subcommands")
connect_scan_list = connect_scan_sub.add_parser(
    "list",
    help="Show the list of connected devices",
)
connect_scan_list.set_defaults(func=_connected_list)
connect_scan_remove = connect_scan_sub.add_parser(
    "remove",
    help="Remove a device from the connected devices list"
)
connect_scan_remove.add_argument(
    "id",
    type=int,
    nargs="?",
    default=None,
    help="index of the connected device to remove (use the 'connect list' command to get the index). " \
         "If not passed, the connected devices are listed and the index is asked interactively"
)
connect_scan_remove.set_defaults(func=_connected_remove)
connect_scan_cli = connect_scan_sub.add_parser(
    "cli",
    help="Connect to a network device from the previous scan using the CLI"
)
connect_scan_cli.add_argument(
    "--id", "-i",
    help="Index of the network device to connect to (use the 'scan list' command to get the index)",
    type=int,
    required=True
)
connect_scan_cli.add_argument(
    "--login", "-l",
    help="Login of the device user",
    type=str,
    required=True
)
connect_scan_cli.add_argument(
    "--password", "-p",
    help="Password of the device user (defaults to the PDEV_DEVICE_PASSWORD " \
         "environment variable, to keep it out of the shell history)",
    type=str,
    default=os.environ.get("PDEV_DEVICE_PASSWORD", os.environ.get("TCD_DEVICE_PASSWORD")),
    required=(os.environ.get("PDEV_DEVICE_PASSWORD") is None
              and os.environ.get("TCD_DEVICE_PASSWORD") is None)
)
connect_scan_cli.set_defaults(func=_connect)
# ---------------------------------------------------------------------- CONNECT


# -------------------------------------------------------------------------- NEW
parser_new = subparser.add_parser(
    "new",
    help="Create a new Torizon project"
)
parser_new.set_defaults(func=_new)
parser_new_sub = parser_new.add_subparsers(title="subcommands")
parser_new_cli = parser_new_sub.add_parser(
    "cli",
    help="Create a new Torizon project using the CLI"
)
parser_new_cli.add_argument(
    "--template", "-t",
    help="Template folder name",
    type=str,
    required=True
)
parser_new_cli.add_argument(
    "--name", "-n",
    help="Name of the project",
    type=str,
    required=True
)
parser_new_cli.add_argument(
    "--container-name", "-c",
    help="Name of the service container",
    type=str,
    required=True
)
parser_new_cli.add_argument(
    "--path", "-p",
    help="Path to create the new project (empty or \".\" uses the current dir)",
    type=str,
    default="."
)
parser_new_cli.add_argument(
    "--field", "-f",
    help="Template custom field as ID=VALUE (can be used multiple times)",
    type=str,
    action="append",
    default=[]
)
parser_new_cli.set_defaults(func=_new_cli)
# -------------------------------------------------------------------------- NEW


# ------------------------------------------------------------------------- INIT
parser_init = subparser.add_parser(
    "init",
    help="Initialize the workspace to work with the target device"
)
parser_init.set_defaults(func=_init_workspace)
# ------------------------------------------------------------------------- INIT


# ------------------------------------------------------------------------ TASKS
parser_tasks = subparser.add_parser(
    "tasks",
    help="Show the list of tasks available on workspace"
)
parser_tasks_sub = parser_tasks.add_subparsers(title="subcommands")
parser_tasks_list = parser_tasks_sub.add_parser(
    "list",
    help="Show the list of tasks available on workspace"
)
parser_tasks_list.set_defaults(func=_tasks_list)
parser_tasks_desc = parser_tasks_sub.add_parser(
    "desc",
    help="Show the description of a given task"
)
parser_tasks_desc.add_argument(
    "label",
    type=str,
    help="Name of the task to show the description"
)
parser_tasks_desc.set_defaults(func=_tasks_desc)
parser_tasks_run = parser_tasks_sub.add_parser(
    "run",
    help="Run a given task"
)
parser_tasks_run.add_argument(
    "label",
    type=str,
    help="Name of the task to run"
)
parser_tasks_run.set_defaults(func=_tasks_run)
# ------------------------------------------------------------------------ TASKS


# ------------------------------------------------------------------------ FETCH
parser_fetch = subparser.add_parser(
    "fetch",
    help="Fetch the latest version of the templates repo"
)
parser_fetch.add_argument(
    "--url", "-u",
    help="The URL of the templates repo",
    default="https://github.com/gaiaBuildSystem/vscode-phobos-templates.git"
)
parser_fetch.add_argument(
    "--branch", "-b",
    help="The branch from the templates repo to fetch",
    default="dev"
)
parser_fetch.add_argument(
    "--tag", "-t",
    help="The tag from the templates repo to fetch",
    default="next"
)
parser_fetch.set_defaults(func=_fetch)
# ------------------------------------------------------------------------ FETCH


# ---------------------------------------------------------------------- VERSION
parser.add_argument(
    "--version", "-v",
    help="Show the version of the Torizon Development Environment",
    action=PrintVersionAction,
    nargs=0
)
# ---------------------------------------------------------------------- VERSION


# FIXME: only export this argument when need to update the bash completion
# Magic completion 🌈
# shtab.add_argument_to(parser, "--print-completion")


try:
    args = parser.parse_args()

    if hasattr(args, "func"):
        args.func(args)
    else:
        parser.print_help()
except KeyboardInterrupt:
    Error_Out(
        "❌ :: User interrupted the process :: ❌",
        Error.EABORT
    )
except subprocess.CalledProcessError as _err:
    # the sub script already reported its own error message, so just
    # forward the exit code unless the user asked for the full stack
    if _PDEV_DEBUG_STACK or _TDC_DEBUG_STACK:
        raise
    sys.exit(_err.returncode)
