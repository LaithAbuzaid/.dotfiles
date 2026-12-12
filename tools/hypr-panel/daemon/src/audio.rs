//! Native PipeWire/PulseAudio event-driven backend via `libpulse-binding` (zero wpctl/pactl forks).

use libpulse_binding::callbacks::ListResult;
use libpulse_binding::context::subscribe::{Facility, InterestMaskSet};
use libpulse_binding::context::{Context, FlagSet, State as ContextState};
use libpulse_binding::def::PortAvailable;
use libpulse_binding::mainloop::threaded::Mainloop;
use libpulse_binding::operation::State as OpState;
use libpulse_binding::proplist::Proplist;
use libpulse_binding::volume::{ChannelVolumes, Volume};
use serde::Serialize;
use std::cell::RefCell;
use std::rc::Rc;
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct OutputDevice {
    pub key: String,
    pub sink_name: String,
    pub sink_index: u32,
    pub port_name: String,
    pub label: String,
    pub icon: &'static str,
    pub active: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct AudioSnapshot {
    pub connected: bool,
    pub default_sink_name: String,
    pub default_source_name: String,
    pub master_volume: i32,
    pub master_muted: bool,
    pub mic_volume: i32,
    pub mic_muted: bool,
    pub devices: Vec<OutputDevice>,
}

#[derive(Debug, Clone)]
pub enum AudioCmd {
    Refresh,
    SetMasterVolume(i32),
    ToggleMasterMute,
    ToggleMicMute,
    SelectDevice {
        sink_name: String,
        port_name: String,
    },
}

fn volume_to_pct(cv: &ChannelVolumes) -> i32 {
    let avg = cv.avg().0 as f64;
    let norm = Volume::NORMAL.0 as f64;
    if norm <= 0.0 {
        return 0;
    }
    ((avg / norm) * 100.0).round().clamp(0.0, 100.0) as i32
}

fn pct_to_volume(pct: i32, channels: u8) -> ChannelVolumes {
    let clamped = pct.clamp(0, 100) as f64 / 100.0;
    let raw = (clamped * Volume::NORMAL.0 as f64).round() as u32;
    let mut cv = ChannelVolumes::default();
    cv.set(channels.max(1), Volume(raw));
    cv
}

fn clean_sink_label(desc: &str, port_desc: &str) -> String {
    let mut short = desc.trim();
    for suffix in [" Analog Stereo", " Pro Audio"] {
        if let Some(stripped) = short.strip_suffix(suffix) {
            short = stripped.trim();
        }
    }
    if let Some(idx) = short.find(" Digital Stereo") {
        short = short[..idx].trim();
    }
    let short_desc = if short.is_empty() {
        if desc.trim().is_empty() {
            "Audio Output"
        } else {
            desc.trim()
        }
    } else {
        short
    };
    if !port_desc.is_empty()
        && !short_desc
            .to_ascii_lowercase()
            .contains(&port_desc.to_ascii_lowercase())
    {
        format!("{port_desc} · {short_desc}")
    } else {
        short_desc.to_string()
    }
}

fn sink_icon(
    sink_name: &str,
    desc: &str,
    port_name: &str,
    port_desc: &str,
    bus: &str,
    form_factor: &str,
) -> &'static str {
    let hay = format!("{sink_name} {desc} {port_name} {port_desc} {bus} {form_factor}")
        .to_ascii_lowercase();
    if hay.contains("bluez") || hay.contains("bluetooth") {
        "󰂯"
    } else if hay.contains("headphone") || hay.contains("headset") {
        "󰋋"
    } else if hay.contains("hdmi") || hay.contains("displayport") {
        "󰡁"
    } else {
        "󰓃"
    }
}

fn device_sort_key(dev: &OutputDevice) -> (u8, u8) {
    let hay = format!("{} {} {}", dev.sink_name, dev.port_name, dev.label).to_ascii_lowercase();
    let tier = if ["headphone", "headset", "bluez", "bluetooth", "usb"]
        .iter()
        .any(|k| hay.contains(k))
    {
        0
    } else if hay.contains("hdmi") || hay.contains("displayport") {
        3
    } else if ["analog", "lineout", "line out", "speaker", "built-in", "alc"]
        .iter()
        .any(|k| hay.contains(k))
    {
        1
    } else {
        2
    };
    (tier, u8::from(!dev.active))
}

#[derive(Clone)]
struct CachedSink {
    name: String,
    channels: u8,
    volume_pct: i32,
    muted: bool,
    devices: Vec<OutputDevice>,
}

#[derive(Clone)]
struct CachedSource {
    name: String,
    volume_pct: i32,
    muted: bool,
}

fn wait_op<T: ?Sized>(ml: &mut Mainloop, op: libpulse_binding::operation::Operation<T>) {
    while op.get_state() == OpState::Running {
        ml.wait();
    }
}

fn query_snapshot(
    ml: &mut Mainloop,
    ctx: &Context,
) -> Option<(AudioSnapshot, Vec<CachedSink>)> {
    ml.lock();
    let intro = ctx.introspect();

    let def_sink: Rc<RefCell<String>> = Rc::new(RefCell::new(String::new()));
    let def_src: Rc<RefCell<String>> = Rc::new(RefCell::new(String::new()));
    let ds1 = def_sink.clone();
    let dsrc1 = def_src.clone();
    let ml_ptr = ml as *mut Mainloop;
    let op_srv = intro.get_server_info(move |info| {
        if let Some(s) = &info.default_sink_name {
            *ds1.borrow_mut() = s.as_ref().to_string();
        }
        if let Some(s) = &info.default_source_name {
            *dsrc1.borrow_mut() = s.as_ref().to_string();
        }
        unsafe { (*ml_ptr).signal(false) };
    });
    wait_op(ml, op_srv);

    let default_sink_name = def_sink.borrow().clone();
    let default_source_name = def_src.borrow().clone();

    let raw_sinks: Rc<RefCell<Vec<CachedSink>>> = Rc::new(RefCell::new(Vec::new()));
    let sinks_cb = raw_sinks.clone();
    let def_sink_cmp = default_sink_name.clone();
    let op_sinks = intro.get_sink_info_list(move |res| match res {
        ListResult::Item(s) => {
            let sname = s.name.as_deref().unwrap_or("").to_string();
            if sname.is_empty() {
                return;
            }
            let sdesc = s.description.as_deref().unwrap_or(&sname);
            let active_port = s
                .active_port
                .as_ref()
                .and_then(|p| p.name.as_deref())
                .unwrap_or("");
            let bus = s.proplist.get_str("device.bus").unwrap_or_default();
            let form = s
                .proplist
                .get_str("device.form_factor")
                .unwrap_or_default();

            let avail_ports: Vec<_> = s
                .ports
                .iter()
                .filter(|p| p.available != PortAvailable::No)
                .collect();

            let mut entries = Vec::new();
            if avail_ports.len() > 1 {
                for p in avail_ports {
                    let pname = p.name.as_deref().unwrap_or("");
                    let pdesc = p.description.as_deref().unwrap_or(pname);
                    let is_active = sname == def_sink_cmp && pname == active_port;
                    entries.push(OutputDevice {
                        key: format!("{sname}::{pname}"),
                        sink_name: sname.clone(),
                        sink_index: s.index,
                        port_name: pname.to_string(),
                        label: clean_sink_label(sdesc, pdesc),
                        icon: sink_icon(&sname, sdesc, pname, pdesc, &bus, &form),
                        active: is_active,
                    });
                }
            } else {
                let first_p = avail_ports.first().copied();
                let pname = first_p
                    .and_then(|p| p.name.as_deref())
                    .unwrap_or(active_port);
                let pdesc = first_p.and_then(|p| p.description.as_deref()).unwrap_or("");
                let port_out = if first_p.is_some() { pname } else { "" };
                entries.push(OutputDevice {
                    key: format!("{sname}::{pname}"),
                    sink_name: sname.clone(),
                    sink_index: s.index,
                    port_name: port_out.to_string(),
                    label: clean_sink_label(sdesc, pdesc),
                    icon: sink_icon(&sname, sdesc, pname, pdesc, &bus, &form),
                    active: sname == def_sink_cmp,
                });
            }

            sinks_cb.borrow_mut().push(CachedSink {
                name: sname,
                channels: s.volume.len().max(1),
                volume_pct: volume_to_pct(&s.volume),
                muted: s.mute,
                devices: entries,
            });
        }
        ListResult::End | ListResult::Error => unsafe { (*ml_ptr).signal(false) },
    });
    wait_op(ml, op_sinks);

    let raw_sources: Rc<RefCell<Vec<CachedSource>>> = Rc::new(RefCell::new(Vec::new()));
    let srcs_cb = raw_sources.clone();
    let op_srcs = intro.get_source_info_list(move |res| match res {
        ListResult::Item(src) => {
            if let Some(name) = &src.name {
                srcs_cb.borrow_mut().push(CachedSource {
                    name: name.as_ref().to_string(),
                    volume_pct: volume_to_pct(&src.volume),
                    muted: src.mute,
                });
            }
        }
        ListResult::End | ListResult::Error => unsafe { (*ml_ptr).signal(false) },
    });
    wait_op(ml, op_srcs);
    ml.unlock();

    let sinks = raw_sinks.borrow().clone();
    let sources = raw_sources.borrow().clone();

    let (master_volume, master_muted) = sinks
        .iter()
        .find(|s| s.name == default_sink_name)
        .or_else(|| sinks.first())
        .map(|s| (s.volume_pct, s.muted))
        .unwrap_or((0, false));

    let (mic_volume, mic_muted) = sources
        .iter()
        .find(|s| s.name == default_source_name)
        .map(|s| (s.volume_pct, s.muted))
        .unwrap_or((0, false));

    let mut devices: Vec<OutputDevice> = sinks
        .iter()
        .flat_map(|s| s.devices.iter().cloned())
        .collect();
    devices.sort_by_key(device_sort_key);

    let snap = AudioSnapshot {
        connected: true,
        default_sink_name,
        default_source_name,
        master_volume,
        master_muted,
        mic_volume,
        mic_muted,
        devices,
    };
    Some((snap, sinks))
}

#[derive(Clone)]
pub struct AudioBackend {
    tx: mpsc::Sender<AudioCmd>,
}

impl AudioBackend {
    pub fn start(on_update: impl Fn(AudioSnapshot) + Send + 'static) -> Self {
        let (tx, rx) = mpsc::channel::<AudioCmd>();
        let tx_sub = tx.clone();

        thread::Builder::new()
            .name("pulse-audio".to_string())
            .spawn(move || {
                let mut backoff_ms = 250u64;
                'reconnect: loop {
                    let Some(mut ml) = Mainloop::new() else {
                        thread::sleep(Duration::from_millis(backoff_ms));
                        backoff_ms = (backoff_ms * 2).min(2000);
                        continue;
                    };
                    let mut proplist = Proplist::new().unwrap_or_else(|| panic!("proplist"));
                    let _ = proplist.set_str(
                        libpulse_binding::proplist::properties::APPLICATION_NAME,
                        "hypr-panel",
                    );
                    let Some(mut ctx) = Context::new_with_proplist(&ml, "hypr-panel", &proplist)
                    else {
                        thread::sleep(Duration::from_millis(backoff_ms));
                        backoff_ms = (backoff_ms * 2).min(2000);
                        continue;
                    };

                    ml.lock();
                    let ml_ptr = &mut ml as *mut Mainloop;
                    ctx.set_state_callback(Some(Box::new(move || unsafe {
                        (*ml_ptr).signal(false);
                    })));

                    if ctx.connect(None, FlagSet::NOFLAGS, None).is_err() {
                        ml.unlock();
                        thread::sleep(Duration::from_millis(backoff_ms));
                        backoff_ms = (backoff_ms * 2).min(2000);
                        continue;
                    }
                    if ml.start().is_err() {
                        ml.unlock();
                        thread::sleep(Duration::from_millis(backoff_ms));
                        backoff_ms = (backoff_ms * 2).min(2000);
                        continue;
                    }

                    loop {
                        match ctx.get_state() {
                            ContextState::Ready => break,
                            ContextState::Failed | ContextState::Terminated => {
                                ml.unlock();
                                ml.stop();
                                on_update(AudioSnapshot::default());
                                thread::sleep(Duration::from_millis(backoff_ms));
                                backoff_ms = (backoff_ms * 2).min(2000);
                                continue 'reconnect;
                            }
                            _ => ml.wait(),
                        }
                    }
                    backoff_ms = 250;

                    let tx_cb = tx_sub.clone();
                    ctx.set_subscribe_callback(Some(Box::new(move |fac, op, _idx| {
                        if matches!(
                            fac,
                            Some(Facility::Sink | Facility::Source | Facility::Server)
                        ) && !matches!(op, None)
                        {
                            let _ = tx_cb.send(AudioCmd::Refresh);
                        }
                    })));
                    let op_sub = ctx.subscribe(
                        InterestMaskSet::SINK | InterestMaskSet::SOURCE | InterestMaskSet::SERVER,
                        move |_ok| unsafe { (*ml_ptr).signal(false) },
                    );
                    wait_op(&mut ml, op_sub);
                    ml.unlock();

                    let mut last_snap: Option<AudioSnapshot> = None;
                    let mut cached_sinks: Vec<CachedSink> = Vec::new();
                    if let Some((snap, sinks)) = query_snapshot(&mut ml, &ctx) {
                        cached_sinks = sinks;
                        last_snap = Some(snap.clone());
                        on_update(snap);
                    }

                    // Event-driven command loop (0% idle CPU)
                    while let Ok(first_cmd) = rx.recv() {
                        let mut cmds = vec![first_cmd];
                        while let Ok(more) = rx.try_recv() {
                            cmds.push(more);
                        }

                        // Check context liveness
                        ml.lock();
                        let alive = ctx.get_state() == ContextState::Ready;
                        ml.unlock();
                        if !alive {
                            ml.stop();
                            on_update(AudioSnapshot::default());
                            continue 'reconnect;
                        }

                        let mut need_refresh = false;
                        for cmd in cmds {
                            match cmd {
                                AudioCmd::Refresh => need_refresh = true,
                                AudioCmd::SetMasterVolume(pct) => {
                                    let target_name = last_snap
                                        .as_ref()
                                        .map(|s| s.default_sink_name.clone())
                                        .unwrap_or_default();
                                    if !target_name.is_empty() {
                                        let ch = cached_sinks
                                            .iter()
                                            .find(|s| s.name == target_name)
                                            .map(|s| s.channels)
                                            .unwrap_or(2);
                                        let cv = pct_to_volume(pct, ch);
                                        ml.lock();
                                        let mut intro = ctx.introspect();
                                        let op1 = intro.set_sink_mute_by_name(
                                            &target_name,
                                            false,
                                            Some(Box::new(move |_| unsafe {
                                                (*ml_ptr).signal(false);
                                            })),
                                        );
                                        wait_op(&mut ml, op1);
                                        let op2 = intro.set_sink_volume_by_name(
                                            &target_name,
                                            &cv,
                                            Some(Box::new(move |_| unsafe {
                                                (*ml_ptr).signal(false);
                                            })),
                                        );
                                        wait_op(&mut ml, op2);
                                        ml.unlock();
                                        need_refresh = true;
                                    }
                                }
                                AudioCmd::ToggleMasterMute => {
                                    if let Some(snap) = &last_snap
                                        && !snap.default_sink_name.is_empty()
                                    {
                                        let target = !snap.master_muted;
                                        ml.lock();
                                        let mut intro = ctx.introspect();
                                        let op = intro.set_sink_mute_by_name(
                                            &snap.default_sink_name,
                                            target,
                                            Some(Box::new(move |_| unsafe {
                                                (*ml_ptr).signal(false);
                                            })),
                                        );
                                        wait_op(&mut ml, op);
                                        ml.unlock();
                                        need_refresh = true;
                                    }
                                }
                                AudioCmd::ToggleMicMute => {
                                    if let Some(snap) = &last_snap
                                        && !snap.default_source_name.is_empty()
                                    {
                                        let target = !snap.mic_muted;
                                        ml.lock();
                                        let mut intro = ctx.introspect();
                                        let op = intro.set_source_mute_by_name(
                                            &snap.default_source_name,
                                            target,
                                            Some(Box::new(move |_| unsafe {
                                                (*ml_ptr).signal(false);
                                            })),
                                        );
                                        wait_op(&mut ml, op);
                                        ml.unlock();
                                        need_refresh = true;
                                    }
                                }
                                AudioCmd::SelectDevice {
                                    sink_name,
                                    port_name,
                                } => {
                                    if !sink_name.is_empty() {
                                        ml.lock();
                                        let op_def = ctx.set_default_sink(&sink_name, move |_| unsafe {
                                            (*ml_ptr).signal(false);
                                        });
                                        wait_op(&mut ml, op_def);

                                        let mut intro = ctx.introspect();
                                        if !port_name.is_empty() {
                                            let op_port = intro.set_sink_port_by_name(
                                                &sink_name,
                                                &port_name,
                                                Some(Box::new(move |_| unsafe {
                                                    (*ml_ptr).signal(false);
                                                })),
                                            );
                                            wait_op(&mut ml, op_port);
                                        }

                                        let input_ids: Rc<RefCell<Vec<u32>>> =
                                            Rc::new(RefCell::new(Vec::new()));
                                        let ids_cb = input_ids.clone();
                                        let op_inputs =
                                            intro.get_sink_input_info_list(move |res| match res {
                                                ListResult::Item(inp) => {
                                                    ids_cb.borrow_mut().push(inp.index);
                                                }
                                                ListResult::End | ListResult::Error => unsafe {
                                                    (*ml_ptr).signal(false);
                                                },
                                            });
                                        wait_op(&mut ml, op_inputs);

                                        for idx in input_ids.borrow().iter().copied() {
                                            let op_mv = intro.move_sink_input_by_name(
                                                idx,
                                                &sink_name,
                                                Some(Box::new(move |_| unsafe {
                                                    (*ml_ptr).signal(false);
                                                })),
                                            );
                                            wait_op(&mut ml, op_mv);
                                        }
                                        ml.unlock();
                                        need_refresh = true;
                                    }
                                }
                            }
                        }

                        if need_refresh {
                            if let Some((snap, sinks)) = query_snapshot(&mut ml, &ctx) {
                                cached_sinks = sinks;
                                if last_snap.as_ref() != Some(&snap) {
                                    last_snap = Some(snap.clone());
                                    on_update(snap);
                                }
                            } else {
                                ml.stop();
                                on_update(AudioSnapshot::default());
                                continue 'reconnect;
                            }
                        }
                    }
                    ml.stop();
                    break;
                }
            })
            .expect("failed to spawn pulse-audio thread");

        Self { tx }
    }

    pub fn send(&self, cmd: AudioCmd) {
        let _ = self.tx.send(cmd);
    }
}
