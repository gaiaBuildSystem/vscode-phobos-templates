#!/usr/bin/env xonsh

# Copyright (c) 2026 MicroHobby <matheus@castello.eng.br>
# Copyright (c) 2025 Toradex
# SPDX-License-Identifier: MIT

##
# This script is used to create a new Torizon project from a template, but
# in an interactive way. The create-from-template script only receive the
# arguments, it does not ask for any input.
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
from torizon_templates_utils.errors import Error,Error_Out
from torizon_templates_utils.colors import Color,BgColor,print

# 1. list the templates
# 2. choose a template
# 3. ask for the project name
# 4. ask for the project container name
# 5. ask for the project path
# 6. ask for the template custom fields
# 7. create

# .1
_templates = []
with open(f"{os.environ['HOME']}/.apollox/templates.json", "r") as f:
    _templates = json.load(f)["Templates"]

print("📦 :: TEMPLATES :: 📦")
for _ix, _template in enumerate(_templates):
    print("")
    print(f"\t [{_ix}] 📦 Template: {_template['folder']}", color=Color.BLACK, bg_color=BgColor.BRIGTH_BLUE)
    print(f"\t\t 📝 Description: {_template['description']}")
    print(f"\t\t 👅 Language: {_template['language']}")
    print(f"\t\t 🏃 Runtime: {_template['runtime']}")
    print("")

# .2
# enable <TAB> completion of the template folder names
_template_names = [_t["folder"] for _t in _templates]

try:
    import readline

    def __template_completer(text, state):
        _matches = [_n for _n in _template_names if _n.startswith(text)]
        return _matches[state] if state < len(_matches) else None

    readline.set_completer_delims(" \t\n")
    readline.set_completer(__template_completer)
    readline.parse_and_bind("tab: complete")
except ImportError:
    # no readline available, the user can still type the name or index
    pass

_template_inp = input("Choose a template (index or name, <TAB> to complete)> ").strip()

# the readline completer is only meaningful for the template prompt
try:
    readline.set_completer(None)
except NameError:
    pass

# the user can also choose the template by its index
if _template_inp.isdigit():
    _ix = int(_template_inp)
    if _ix < 0 or _ix >= len(_templates):
        Error_Out(
            f"❌ :: Template index [{_ix}] out of range :: ❌",
            Error.ENOFOUND
        )
    _template_inp = _templates[_ix]["folder"]

# check sanity
if not _template_inp or _template_inp == "":
    Error_Out(
        "❌ :: Template can not be empty :: ❌",
        Error.EUSER
    )

_template = None

for _t in _templates:
    if _t["folder"] == _template_inp:
        _template = _t
        break

if not _template:
    Error_Out(
        f"❌ :: Template [{_template_inp}] not found :: ❌",
        Error.ENOFOUND
    )

# .3
_project_name = input("Project name> ")

# check sanity
if not _project_name or _project_name == "":
    Error_Out(
        "❌ :: Project name can not be empty :: ❌",
        Error.EUSER
    )

# .4
_project_container_name = input("Project container name> ")

# check sanity
if not _project_container_name or _project_container_name == "":
    Error_Out(
        "❌ :: Project container name can not be empty :: ❌",
        Error.EUSER
    )

# .5
# the caller working dir is passed as first argument, fallback to /workspace
_caller_pwd = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else "/workspace"

_project_path = input(f"Project path (empty or . for {_caller_pwd})> ").strip()

# empty or "." means the caller current working dir
if _project_path in ("", "."):
    _project_path = _caller_pwd
else:
    # Resolve relative paths to absolute paths based on the /workspace dir
    _project_path = os.path.abspath(os.path.join("/workspace", _project_path))

if not os.path.exists(_project_path):
    Error_Out(
        "❌ :: Project path does not exists :: ❌",
        Error.ENOFOUND
    )

if os.path.exists(f"{_project_path}/{_project_name}"):
    Error_Out(
        f"❌ :: Project path with project name [{_project_path}/{_project_name}] already exists :: ❌",
        Error.EINVAL
    )

# .6
# ask for the template custom fields (if any)
_custom_fields = []
for _cf in _template.get("customFields", []):
    _default = _cf.get("default", "")
    _hint = _cf.get("placeHolder", "") or _cf.get("description", "")
    if _hint:
        print(f"\t{_hint}")

    _value = input(f"{_cf.get('label', _cf['id'])}> ")
    if _value == "":
        _value = _default

    if not re.match(_cf.get("validRegex", "^.*$"), _value):
        Error_Out(
            f"❌ :: {_cf.get('errorMessage', 'Invalid value')} :: ❌",
            Error.EINVAL
        )

    _custom_fields.append({ **_cf, "value": _value })

_custom_fields_args = []
if len(_custom_fields) > 0:
    _custom_fields_args = ["--customFields", json.dumps(_custom_fields)]

# .7
print("🆕 Creating project...", color=Color.YELLOW)

xonsh ./create-from-template.xsh \
    @(f"{os.environ['HOME']}/.apollox/{_template['folder']}") \
    @(_project_name) \
    @(_project_name) \
    @(_project_container_name) \
    @(_project_path) \
    @(_template["folder"]) \
    @(False) \
    @(False) \
    @(_custom_fields_args)

print(f"✅ Project [{_project_name}] created!", color=Color.GREEN)
