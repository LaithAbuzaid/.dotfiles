#!/usr/bin/env bash
# Toggle the focused monitor between an occupied workspace and the lowest empty
# workspace in 1-5 (Windows/KDE-style Win+D).
# Game-safe: never minimizes, moves, resizes, hides, or unfullscreens windows.
set -euo pipefail

raw="$(hyprctl -j --batch "monitors ; workspaces ; workspacerules" 2>/dev/null)" || exit 0

mapfile -t info < <(
    jq -rs '
        def mon_matches($m; $sel):
            ($sel != null) and ($sel != "") and (
                $sel == $m.name
                or (
                    ($sel | startswith("desc:"))
                    and (($m.description // "") | startswith($sel | ltrimstr("desc:")))
                )
            );

        (.[0] // []) as $monitors |
        (.[1] // []) as $workspaces |
        (.[2] // []) as $rules |

        ($monitors | map(select(.disabled != true))) as $connected |
        ($connected | map(select(.focused == true)) | first) as $mon |

        if $mon == null then
            empty
        else
            ($mon.activeWorkspace.id) as $active_id |
            ($workspaces | map(select(.id == $active_id)) | first) as $active_ws |
            ($active_ws.windows // 0) as $active_windows |
            ($workspaces | map(select((.windows // 0) > 0) | .id)) as $occupied |
            ($connected | map(select(.name != $mon.name) | .activeWorkspace.id)) as $other_active |

            (
                if $active_windows == 0 then
                    ""
                else
                    (
                        [range(1; 6)]
                        | map(
                            . as $id |
                            ($id | tostring) as $id_s |
                            ($rules | map(select((.enabled // true) and (.workspaceString == $id_s) and ((.monitor // "") != ""))) | last) as $rule |
                            select(
                                ($id != $active_id)
                                and (($occupied | index($id)) == null)
                                and (($other_active | index($id)) == null)
                                and (
                                    ($rule == null)
                                    or mon_matches($mon; $rule.monitor)
                                    or ([$connected[] | select(mon_matches(.; $rule.monitor))] | length == 0)
                                )
                            )
                        )
                        | first // ""
                    ) | tostring
                end
            ) as $desktop_ws |

            (if ($occupied | length) > 0 then "," + ($occupied | map(tostring) | join(",")) + "," else "" end) as $occupied_csv |
            (if ($other_active | length) > 0 then "," + ($other_active | map(tostring) | join(",")) + "," else "" end) as $other_active_csv |

            "\($mon.name)\n\($active_id)\n\($active_windows)\n\($desktop_ws)\n\($occupied_csv)\n\($other_active_csv)"
        end
    ' <<< "$raw"
)

focused_monitor="${info[0]:-}"
active_id="${info[1]:-}"
active_windows="${info[2]:-0}"
desktop_ws="${info[3]:-}"
occupied_csv="${info[4]:-}"
other_active_csv="${info[5]:-}"

[ -n "$focused_monitor" ] && [[ "$active_id" =~ ^[0-9]+$ ]] || exit 0

state_file="${XDG_RUNTIME_DIR:-/tmp}/hypr-show-desktop-${HYPRLAND_INSTANCE_SIGNATURE:-default}-${focused_monitor}.state"
dry_run=0
[ "${1:-}" = "--dry-run" ] && dry_run=1

# Branch 1: Focused workspace is empty -> restore prev_ws if valid, else clear stale state & no-op.
if [ "$active_windows" -eq 0 ]; then
    saved_prev=""
    saved_desktop=""
    if [ -r "$state_file" ]; then
        while IFS='=' read -r k v; do
            case "$k" in
                prev_ws)    saved_prev="$v" ;;
                desktop_ws) saved_desktop="$v" ;;
            esac
        done < "$state_file"
    fi

    if [[ "$saved_prev" =~ ^[1-9][0-9]*$ ]] \
        && [[ "$saved_desktop" =~ ^[1-9][0-9]*$ ]] \
        && [ "$active_id" = "$saved_desktop" ] \
        && [[ "$occupied_csv" == *,"${saved_prev}",* ]] \
        && [[ "$other_active_csv" != *,"${saved_prev}",* ]]; then
        if [ "$dry_run" -eq 1 ]; then
            printf '%s\n' "$saved_prev"
        else
            rm -f "$state_file"
            hyprctl -q dispatch "hl.dsp.focus({ workspace = ${saved_prev}, on_current_monitor = true })"
        fi
    else
        [ "$dry_run" -eq 1 ] || rm -f "$state_file"
    fi
    exit 0
fi

# Branch 2: Focused workspace has >= 1 window -> jump to lowest empty workspace in 1-5 and save state.
# If all 1-5 are occupied (desktop_ws empty), exit without modifying any state file.
case "$desktop_ws" in
    [1-5])
        if [ "$dry_run" -eq 1 ]; then
            printf '%s\n' "$desktop_ws"
        else
            printf 'prev_ws=%s\ndesktop_ws=%s\n' "$active_id" "$desktop_ws" > "$state_file"
            hyprctl -q dispatch "hl.dsp.focus({ workspace = ${desktop_ws}, on_current_monitor = true })"
        fi
        ;;
esac
