#!/usr/bin/python3
"""Temporary GTK3 setup UI. Not installed as an application or desktop entry."""
from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import zipfile
from pathlib import Path

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GLib, Gtk  # noqa: E402

from assessment import assess
from workstation_profile import MODULES, MODULE_DESCRIPTIONS, PRESETS, PROFILE_DESCRIPTIONS, SECURITY_CATEGORIES, engine_arguments, normalise, read_profile, save_profile

STYLE = b"""
window, .workspace { background: #101218; color: #D8DEE9; }
label { color: #D8DEE9; }
.muted { color: #8993A4; }
.section { background: #191D26; border: 1px solid #343A49; border-radius: 12px; padding: 14px; }
.hero { color: #48D597; font-size: 23px; font-weight: bold; }
.subheading { font-weight: bold; font-size: 15px; }
button { background: #292F3C; color: #D8DEE9; border-radius: 7px; padding: 8px 14px; }
button:hover { background: #394251; }
.primary { background: #8C3042; color: #FFFFFF; font-weight: bold; }
.primary:hover { background: #B52B40; }
entry, combobox, textview { color: #D8DEE9; background: #141922; }
textview text { background: #0C1017; color: #64DFA7; font-family: monospace; }
progressbar trough { background: #303747; min-height: 10px; border-radius: 10px; }
progressbar progress { background: #48D597; border-radius: 10px; }
"""


def apply_style() -> None:
    provider = Gtk.CssProvider()
    provider.load_from_data(STYLE)
    screen = Gdk.Screen.get_default()
    if screen:
        Gtk.StyleContext.add_provider_for_screen(
            screen, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
        )


def label(text: str, css: str | None = None) -> Gtk.Label:
    widget = Gtk.Label(label=text, xalign=0)
    if css:
        widget.get_style_context().add_class(css)
    return widget


def panel(vertical: bool = True, spacing: int = 12) -> Gtk.Box:
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL if vertical else Gtk.Orientation.HORIZONTAL, spacing=spacing)
    box.get_style_context().add_class("section")
    return box


class WorkstationWindow(Gtk.Window):
    def __init__(self, engine: Path) -> None:
        super().__init__(title="Debian Workstation Manager — Setup")
        self.engine = engine
        self.process: subprocess.Popen | None = None
        self.running = False
        self.current_task = ""
        self._applying_preset = False
        self.page_names = ("Welcome", "Assessment", "Profile", "Customisation", "Review", "Installation", "Results")
        self.page_index = 0
        self.profile_path = Path.home() / ".config/debian-workstation-manager/last-profile.ini"
        self.set_default_size(1100, 760)
        self.set_position(Gtk.WindowPosition.CENTER)
        self.connect("delete-event", self.on_close)
        apply_style()

        main = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        main.set_border_width(18)
        main.get_style_context().add_class("workspace")
        self.add(main)

        main.pack_start(label("DEBIAN 13  //  WORKSTATION MANAGER", "hero"), False, False, 0)
        main.pack_start(label("Temporary setup application • Nothing is installed into the applications menu", "muted"), False, False, 0)

        layout = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
        main.pack_start(layout, True, True, 0)
        sidebar = panel()
        sidebar.set_size_request(175, -1)
        layout.pack_start(sidebar, False, False, 0)
        self.step_labels = []
        for index, name in enumerate(self.page_names):
            indicator = label(f"{index + 1:02d}  {name}")
            sidebar.pack_start(indicator, False, False, 3)
            self.step_labels.append(indicator)
        self.stack = Gtk.Stack()
        self.stack.set_transition_type(Gtk.StackTransitionType.SLIDE_LEFT_RIGHT)
        layout.pack_start(self.stack, True, True, 0)
        welcome = panel()
        welcome.pack_start(label("Welcome to your Debian 13 workstation", "hero"), False, False, 0)
        welcome.pack_start(label("This temporary wizard installs packages and configures XFCE. Back up important data first; keep the launching terminal open for authentication."), False, False, 0)
        self.stack.add_named(welcome, "Welcome")
        assessment = panel()
        assessment.pack_start(label("READ-ONLY SYSTEM ASSESSMENT", "subheading"), False, False, 0)
        self.assessment_label = label("Checking system readiness…")
        assessment.pack_start(self.assessment_label, False, False, 0)
        self.stack.add_named(assessment, "Assessment")
        left = panel()
        left.set_size_request(370, -1)
        self.stack.add_named(left, "Profile")
        left.pack_start(label("INSTALLATION PROFILE", "subheading"), False, False, 0)

        self.preset = Gtk.ComboBoxText()
        for name in PRESETS:
            self.preset.append_text(name)
        self.preset.set_active(0)
        self.preset.connect("changed", self.on_preset)
        left.pack_start(self.preset, False, False, 0)
        self.profile_description = label(PROFILE_DESCRIPTIONS["Complete"], "muted")
        self.profile_description.set_line_wrap(True)
        left.pack_start(self.profile_description, False, False, 0)
        customise = panel()
        customise_scroll = Gtk.ScrolledWindow()
        customise_scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        customise_scroll.add(customise)
        self.stack.add_named(customise_scroll, "Customisation")
        customise.pack_start(label("MODULES TO CONFIGURE", "subheading"), False, False, 5)

        self.checks: dict[str, Gtk.CheckButton] = {}
        for module in MODULES:
            check = Gtk.CheckButton(label={"kali-default": "Kali Default (official container, ~13 GB)",
                                           "security": "Debian security tools (selected categories)",
                                           "vm-integration": "VM integration (guest agents, host shared folder)",
                                           "desktop-prefs": "Desktop preferences (Dolphin Places, optional dark mode)",
                                           "artex": "ARTEX platform (Docker, tools, browser, Ghidra, MCP; ~20 GB)",
                                           }.get(module, module.capitalize()))
            if module in MODULE_DESCRIPTIONS:
                check.set_tooltip_text(MODULE_DESCRIPTIONS[module])
            check.set_active(True)
            check.connect("toggled", self.on_module_toggle)
            self.checks[module] = check
            customise.pack_start(check, False, False, 0)

        customise.pack_start(label("SECURITY CATEGORIES", "subheading"), False, False, 4)
        self.security_checks = {}
        category_grid = Gtk.Grid(column_spacing=20, row_spacing=4)
        customise.pack_start(category_grid, False, False, 0)
        for index, category in enumerate(SECURITY_CATEGORIES):
            check = Gtk.CheckButton(label=category.replace("-", " ").title())
            check.set_active(True)
            self.security_checks[category] = check
            category_grid.attach(check, index // 3, index % 3, 1, 1)

        self.external = Gtk.CheckButton(label="Allow verified external application sources")
        self.external.set_active(True)
        customise.pack_start(self.external, False, False, 0)
        self.unlock = Gtk.CheckButton(label="Also disable automatic screen locking (less secure)")
        customise.pack_start(self.unlock, False, False, 0)
        self.dark_mode = Gtk.CheckButton(label="Dark mode (optional: changes the GTK and window theme; needs Desktop preferences)")
        self.dark_mode.set_active(False)
        customise.pack_start(self.dark_mode, False, False, 0)

        review = panel()
        review.pack_start(label("REVIEW YOUR INSTALLATION PLAN", "subheading"), False, False, 0)
        self.review_label = label("Choose your options, then review here.")
        review.pack_start(self.review_label, False, False, 0)
        self.stack.add_named(review, "Review")

        right = panel()
        self.stack.add_named(right, "Installation")
        right.pack_start(label("INSTALLATION ACTIVITY", "subheading"), False, False, 0)
        self.status = label("Ready. Preview the planned changes before installing.", "muted")
        self.status.set_line_wrap(True)
        right.pack_start(self.status, False, False, 0)
        self.progress = Gtk.ProgressBar()
        self.progress.set_show_text(True)
        self.progress.set_text("Not started")
        right.pack_start(self.progress, False, False, 0)

        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.AUTOMATIC, Gtk.PolicyType.AUTOMATIC)
        scroll.set_vexpand(True)
        self.output = Gtk.TextView()
        self.output.set_editable(False)
        self.output.set_cursor_visible(False)
        self.output.set_wrap_mode(Gtk.WrapMode.WORD_CHAR)
        self.buffer = self.output.get_buffer()
        self.buffer.set_text("Welcome! Select a profile, then click Preview changes.\n")
        scroll.add(self.output)
        right.pack_start(scroll, True, True, 0)

        buttons = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        main.pack_start(buttons, False, False, 0)
        self.back_button = Gtk.Button(label="← Back")
        self.back_button.connect("clicked", lambda *_: self.navigate(
            4 if self.page_index == 6 and self.current_task == "preview" else self.page_index - 1))
        buttons.pack_start(self.back_button, False, False, 0)
        self.next_button = Gtk.Button(label="Next →")
        self.next_button.connect("clicked", self.on_next)
        buttons.pack_end(self.next_button, False, False, 0)
        self.preview_button = Gtk.Button(label="Preview changes")
        self.preview_button.connect("clicked", self.on_preview)
        buttons.pack_start(self.preview_button, False, False, 0)
        self.save_button = Gtk.Button(label="Save profile")
        self.save_button.connect("clicked", self.on_save)
        buttons.pack_start(self.save_button, False, False, 0)
        self.install_button = Gtk.Button(label="Install selected")
        self.install_button.get_style_context().add_class("primary")
        self.install_button.connect("clicked", self.on_install)
        buttons.pack_end(self.install_button, False, False, 0)

        results = panel()
        results.pack_start(label("INSTALLATION RESULTS", "subheading"), False, False, 0)
        self.result_label = label("Installation not started.")
        self.result_label.set_selectable(True)
        results.pack_start(self.result_label, False, False, 0)
        for caption, handler in (("Copy Results", self.copy_results), ("Save Installation Log", self.save_log), ("Export Diagnostics", self.export_diagnostics)):
            button = Gtk.Button(label=caption)
            button.connect("clicked", handler)
            results.pack_start(button, False, False, 0)
        self.stack.add_named(results, "Results")

        self.load_saved_profile()
        self.navigate(0)
        threading.Thread(target=self.assess_worker, daemon=True).start()

    def assess_worker(self) -> None:
        results = assess()
        GLib.idle_add(self.assessment_label.set_text, "\n".join(
            f"{'✓' if ready else '⚠'} {name}: {value}" for name, value, ready in results))

    def navigate(self, index: int) -> None:
        if self.running or index < 0 or index >= len(self.page_names):
            return
        if index == 4:
            try:
                config = self.configuration()
            except ValueError as exc:
                self.error_dialog(str(exc)); return
            self.review_label.set_text(
                "Modules: " + ", ".join(config["modules"]) + "\nSecurity: " +
                (", ".join(config["security_categories"]) if "security" in config["modules"] else "Not selected") +
                "\nKali default: " + ("Official Kali rolling container (~13+ GiB)" if "kali-default" in config["modules"] else "Not selected") +
                "\nDesktop appearance: " + ("Dark mode (opt-in)" if config["dark_mode"] else "Not modified") +
                "\nScreensaver: Disabled (requested)" +
                "\nExternal sources: " + ("Allowed" if config["external"] else "Disabled") +
                "\nAutomatic lock: " + ("Disabled (opt-in)" if config["unlock"] else "Unchanged"))
        self.page_index = index
        self.stack.set_visible_child_name(self.page_names[index])
        self.back_button.set_sensitive(index > 0 and (index < 5 or (index == 6 and self.current_task == "preview")))
        self.next_button.set_sensitive(index < 4)
        self.preview_button.set_sensitive(index == 4)
        self.install_button.set_sensitive(index == 4)
        self.save_button.set_sensitive(index in (2, 3, 4))
        for step, item in enumerate(self.step_labels):
            item.set_markup(f"<b>{step+1:02d}  {self.page_names[step]}</b>" if step == index else
                            f"{step+1:02d}  {self.page_names[step]}")

    def on_next(self, *_args: object) -> None:
        self.navigate(self.page_index + 1)

    def on_preset(self, *_args: object) -> None:
        name = self.preset.get_active_text() or "Complete"
        self.profile_description.set_text(PROFILE_DESCRIPTIONS[name])
        self._applying_preset = True
        try:
            for module, check in self.checks.items():
                check.set_active(module in PRESETS[name])
        finally:
            self._applying_preset = False

    def on_module_toggle(self, *_args: object) -> None:
        if self._applying_preset:
            return
        self.preset.handler_block_by_func(self.on_preset)
        self.preset.set_active(list(PRESETS).index("Custom"))
        self.preset.handler_unblock_by_func(self.on_preset)
        self.profile_description.set_text(PROFILE_DESCRIPTIONS["Custom"])

    def configuration(self) -> dict:
        modules = [name for name, check in self.checks.items() if check.get_active()]
        return normalise(
            modules,
            self.external.get_active(),
            self.unlock.get_active(),
            [name for name, check in self.security_checks.items() if check.get_active()],
            self.dark_mode.get_active(),
        )

    def load_saved_profile(self) -> None:
        if not self.profile_path.exists():
            return
        try:
            config = read_profile(self.profile_path)
        except ValueError:
            return
        self.preset.set_active(list(PRESETS).index("Custom"))
        for module, check in self.checks.items():
            check.set_active(module in config["modules"])
        self.external.set_active(config["external"])
        self.unlock.set_active(config["unlock"])
        self.dark_mode.set_active(config["dark_mode"])
        for category, check in self.security_checks.items():
            check.set_active(category in config["security_categories"])

    def error_dialog(self, message: str) -> None:
        dialog = Gtk.MessageDialog(
            transient_for=self, modal=True, message_type=Gtk.MessageType.ERROR,
            buttons=Gtk.ButtonsType.OK, text=message,
        )
        dialog.run()
        dialog.destroy()

    def on_save(self, *_args: object) -> None:
        try:
            save_profile(self.profile_path, self.configuration())
        except (ValueError, OSError) as exc:
            self.error_dialog(str(exc))
            return
        self.status.set_text(f"Saved profile: {self.profile_path}")

    def on_preview(self, *_args: object) -> None:
        self.start_task(preview=True)

    def on_install(self, *_args: object) -> None:
        try:
            config = self.configuration()
        except ValueError as exc:
            self.error_dialog(str(exc))
            return
        if 'artex' in config['modules']:
            try:
                artex_free = shutil.disk_usage('/var/lib').free
            except OSError as exc:
                self.error_dialog(f'Cannot check ARTEX storage: {exc}')
                return
            artex_required = 20 + (22 if 'kali-default' in config['modules'] else 0)
            if artex_free < artex_required * 1024 ** 3:
                self.error_dialog(
                    f'ARTEX container builds need about {artex_required} GiB free under /var/lib. '
                    f'Only {artex_free / 1024 ** 3:.1f} GiB is available. '
                    'Expand the VM disk or deselect ARTEX before installing.'
                )
                return
        if 'kali-default' in config['modules']:
            try:
                free_bytes = shutil.disk_usage(Path.home()).free
            except OSError as exc:
                self.error_dialog(f'Cannot check Kali storage: {exc}')
                return
            required = 22 + 4 * sum(m in config['modules'] for m in ('applications', 'security', 'development'))
            if free_bytes < required * 1024 ** 3:
                self.error_dialog(
                    f'Selected modules need a conservative {required} GiB free on the home filesystem. '
                    f'Only {free_bytes / 1024 ** 3:.1f} GiB is available. '
                    'Expand the disk or deselect Kali Default before installing.'
                )
                return
        message = (
            "This will install packages and change system/user configuration.\n\n"
            f"Modules: {', '.join(config['modules'])}\n"
            f"Desktop appearance: {'dark mode (opt-in)' if config['dark_mode'] else 'unchanged'}\n"
            f"External sources: {'allowed' if config['external'] else 'disabled'}\n\n"
            "Keep the launching terminal available for any sudo password prompt. "
            "Have a backup before continuing."
        )
        dialog = Gtk.MessageDialog(
            transient_for=self, modal=True, message_type=Gtk.MessageType.WARNING,
            buttons=Gtk.ButtonsType.YES_NO, text="Start the installation?",
        )
        dialog.format_secondary_text(message)
        accepted = dialog.run() == Gtk.ResponseType.YES
        dialog.destroy()
        if not accepted:
            return
        try:
            save_profile(self.profile_path, config)
        except OSError as exc:
            self.error_dialog(f"Could not save configuration: {exc}")
            return
        self.start_task(preview=False)

    def start_task(self, preview: bool) -> None:
        if self.running:
            return
        try:
            config = self.configuration()
        except ValueError as exc:
            self.error_dialog(str(exc))
            return
        args = ["bash", str(self.engine), "--automatic"]
        if preview:
            args.append("--dry-run")
        args.extend(engine_arguments(config))
        self.current_task = "preview" if preview else "installation"
        self.navigate(5)
        self.running = True
        self.preview_button.set_sensitive(False)
        self.install_button.set_sensitive(False)
        self.save_button.set_sensitive(False)
        self.progress.set_fraction(0)
        self.progress.set_text("Starting...")
        self.buffer.set_text("")
        self.status.set_text("Running " + self.current_task + "…")
        worker = threading.Thread(target=self.run_engine, args=(args,), daemon=True)
        self.last_activity = time.monotonic()
        GLib.timeout_add_seconds(10, self.activity_tick)
        worker.start()

    def run_engine(self, args: list[str]) -> None:
        try:
            self.process = subprocess.Popen(
                args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, bufsize=1, stdin=None,
            )
            assert self.process.stdout is not None
            for line in self.process.stdout:
                GLib.idle_add(self.append_line, line)
            result = self.process.wait()
        except OSError as exc:
            GLib.idle_add(self.append_line, f"Failed to run installer: {exc}\n")
            result = 127
        GLib.idle_add(self.complete_task, result)

    def append_line(self, line: str) -> bool:
        self.last_activity = time.monotonic()
        end = self.buffer.get_end_iter()
        self.buffer.insert(end, line)
        self.output.scroll_to_iter(self.buffer.get_end_iter(), 0, False, 0, 0)
        match = re.search(r"MODULE\s+(\d+)/(\d+):\s+([a-z-]+)", line)
        if match:
            current, total, module = match.groups()
            self.progress.set_fraction((int(current) - 1) / max(1, int(total)))
            self.progress.set_text(f"Stage {current}/{total}: {module}")
        if "WARNING:" in line or "[FAIL" in line or "sudo:" in line:
            self.status.set_text(line.strip()[-180:])
        return False

    def complete_task(self, return_code: int) -> bool:
        self.running = False
        self.process = None
        self.preview_button.set_sensitive(True)
        self.install_button.set_sensitive(True)
        self.save_button.set_sensitive(True)
        if return_code == 0:
            self.progress.set_fraction(1)
            self.progress.set_text("Finished")
            self.status.set_text(self.current_task.capitalize() + " completed. Review the output above.")
        elif return_code == 75:
            self.progress.set_text("Fresh login required")
            self.status.set_text("Log out, log back in, then run ./setup.sh --resume in a terminal.")
        else:
            self.progress.set_text("Needs attention")
            self.status.set_text(f"Exited with code {return_code}. Read the output; use --resume or --repair if appropriate.")
        activity = self.buffer.get_text(self.buffer.get_start_iter(), self.buffer.get_end_iter(), True)
        failures = re.findall(r'WARNING: (.*(?:failed|Failed|unavailable|requires|Cannot).*)', activity)
        apt_errors = [line.strip() for line in activity.splitlines() if line.startswith("E: ")]
        failures = (apt_errors[-4:] + failures)
        failure_summary = ('\nProblems recorded:\n' + '\n'.join('• ' + line[:130] for line in failures[:8])) if failures else ''
        self.result_label.set_text(
            f"{self.current_task.title()} exited with code {return_code}.\n"
            + ("Preview made no changes. " if self.current_task == "preview" else "")
            + ("Completed successfully. " if return_code == 0 else "Review the log and run ./setup.sh --resume to retry incomplete modules. ")
            + failure_summary
            + "\nSee the installation activity output for detailed warnings and logs.")
        self.navigate(6)
        return False

    def activity_tick(self) -> bool:
        if not self.running:
            return False
        elapsed = int(time.monotonic() - self.last_activity)
        if elapsed >= 10:
            self.status.set_text(f"No new output for {elapsed}s; process may still be working. Check launching terminal if authentication is needed.")
        return True

    def activity_text(self) -> str:
        return self.buffer.get_text(self.buffer.get_start_iter(), self.buffer.get_end_iter(), True)

    def copy_results(self, *_args):
        Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).set_text(self.result_label.get_text() + "\n\n" + self.activity_text(), -1)

    def choose_save(self, name):
        dialog = Gtk.FileChooserDialog(title="Save diagnostics", parent=self, action=Gtk.FileChooserAction.SAVE)
        dialog.add_buttons("Cancel", Gtk.ResponseType.CANCEL, "Save", Gtk.ResponseType.ACCEPT)
        dialog.set_current_name(name)
        dialog.set_do_overwrite_confirmation(True)
        path = dialog.get_filename() if dialog.run() == Gtk.ResponseType.ACCEPT else None
        dialog.destroy()
        return Path(path) if path else None

    def save_log(self, *_args):
        path = self.choose_save("workstation-installation.log")
        if path:
            try:
                path.write_text(self.activity_text(), encoding="utf-8")
            except OSError as exc:
                self.error_dialog(str(exc))

    def export_diagnostics(self, *_args):
        path = self.choose_save("workstation-diagnostics.zip")
        if not path:
            return
        try:
            root = Path(os.environ.get("XDG_STATE_HOME", str(Path.home() / ".local/state"))) / "debian-workstation"
            with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
                archive.writestr("gui-output.txt", self.activity_text())
                archive.writestr("results.txt", self.result_label.get_text())
                pointer = root / "latest-run"
                if self.current_task == "installation" and pointer.is_file():
                    run = pointer.read_text().strip()
                    if re.fullmatch(r"[0-9-]+", run):
                        for name in ("setup.log", "manifest.tsv", "plan.tsv", "kali-inventory.tsv"):
                            source = root / "runs" / run / name
                            if source.is_file():
                                archive.write(source, name)
        except OSError as exc:
            self.error_dialog(str(exc))

    def on_close(self, *_args: object) -> bool:
        if self.running:
            self.error_dialog("An installation task is running. Wait until it finishes before closing the window.")
            return True
        Gtk.main_quit()
        return False


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--engine", type=Path, required=True)
    options = parser.parse_args()
    window = WorkstationWindow(options.engine.resolve())
    window.show_all()
    Gtk.main()
    return 0


if __name__ == "__main__":
    sys.exit(main())
