use std::ffi::c_void;
use std::os::raw::{c_char, c_int, c_uint, c_ulonglong};

#[repr(C)]
#[derive(Default)]
struct NvmlUtilization {
    gpu: c_uint,
    memory: c_uint,
}

#[repr(C)]
#[derive(Default)]
struct NvmlMemory {
    total: c_ulonglong,
    free: c_ulonglong,
    used: c_ulonglong,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct GpuSample {
    pub util_pct: u32,
    pub temp_c: u32,
    pub mem_used_mib: u64,
    pub mem_total_mib: u64,
}

impl GpuSample {
    pub fn to_waybar_json(self) -> String {
        let cls = if self.temp_c >= 85 {
            "critical"
        } else if self.temp_c >= 80 {
            "warning"
        } else {
            ""
        };
        serde_json::json!({
            "text": format!("󰢮 {}% {}°C", self.util_pct, self.temp_c),
            "tooltip": format!(
                "RTX 4060 · {}% util · {}°C · {}/{} MiB VRAM",
                self.util_pct, self.temp_c, self.mem_used_mib, self.mem_total_mib
            ),
            "class": cls,
        })
        .to_string()
    }
}

pub fn paused_waybar_json() -> String {
    serde_json::json!({
        "text": "󰢮 PAUSED",
        "tooltip": "GPU telemetry paused (Game Mode active)",
        "class": "paused",
    })
    .to_string()
}

pub fn offline_waybar_json() -> String {
    serde_json::json!({
        "text": "󰢮 OFF",
        "tooltip": "NVIDIA driver unavailable",
        "class": "paused",
    })
    .to_string()
}

type FnNvmlInitV2 = unsafe extern "C" fn() -> c_int;
type FnNvmlShutdown = unsafe extern "C" fn() -> c_int;
type FnNvmlGetHandle = unsafe extern "C" fn(c_uint, *mut *mut c_void) -> c_int;
type FnNvmlGetUtil = unsafe extern "C" fn(*mut c_void, *mut NvmlUtilization) -> c_int;
type FnNvmlGetTemp = unsafe extern "C" fn(*mut c_void, c_uint, *mut c_uint) -> c_int;
type FnNvmlGetMem = unsafe extern "C" fn(*mut c_void, *mut NvmlMemory) -> c_int;

pub struct NvmlHandle {
    lib: *mut c_void,
    device: *mut c_void,
    shutdown_fn: FnNvmlShutdown,
    get_util_fn: FnNvmlGetUtil,
    get_temp_fn: FnNvmlGetTemp,
    get_mem_fn: FnNvmlGetMem,
}

unsafe impl Send for NvmlHandle {}

unsafe fn load_sym<T>(lib: *mut c_void, name: &[u8]) -> Option<T> {
    let ptr = unsafe { libc::dlsym(lib, name.as_ptr().cast::<c_char>()) };
    if ptr.is_null() {
        return None;
    }
    Some(unsafe { std::mem::transmute_copy(&ptr) })
}

impl NvmlHandle {
    pub fn open() -> Option<Self> {
        let lib = unsafe {
            libc::dlopen(
                b"libnvidia-ml.so.1\0".as_ptr().cast::<c_char>(),
                libc::RTLD_LAZY | libc::RTLD_LOCAL,
            )
        };
        if lib.is_null() {
            return None;
        }

        let Some(init_fn) = (unsafe { load_sym::<FnNvmlInitV2>(lib, b"nvmlInit_v2\0") }) else {
            unsafe { libc::dlclose(lib) };
            return None;
        };
        let Some(shutdown_fn) = (unsafe { load_sym::<FnNvmlShutdown>(lib, b"nvmlShutdown\0") })
        else {
            unsafe { libc::dlclose(lib) };
            return None;
        };
        let Some(get_handle_fn) =
            (unsafe { load_sym::<FnNvmlGetHandle>(lib, b"nvmlDeviceGetHandleByIndex_v2\0") })
        else {
            unsafe { libc::dlclose(lib) };
            return None;
        };
        let Some(get_util_fn) =
            (unsafe { load_sym::<FnNvmlGetUtil>(lib, b"nvmlDeviceGetUtilizationRates\0") })
        else {
            unsafe { libc::dlclose(lib) };
            return None;
        };
        let Some(get_temp_fn) =
            (unsafe { load_sym::<FnNvmlGetTemp>(lib, b"nvmlDeviceGetTemperature\0") })
        else {
            unsafe { libc::dlclose(lib) };
            return None;
        };
        let Some(get_mem_fn) =
            (unsafe { load_sym::<FnNvmlGetMem>(lib, b"nvmlDeviceGetMemoryInfo\0") })
        else {
            unsafe { libc::dlclose(lib) };
            return None;
        };

        if unsafe { init_fn() } != 0 {
            unsafe { libc::dlclose(lib) };
            return None;
        }

        let mut device: *mut c_void = std::ptr::null_mut();
        if unsafe { get_handle_fn(0, &mut device) } != 0 || device.is_null() {
            unsafe {
                shutdown_fn();
                libc::dlclose(lib);
            }
            return None;
        }

        Some(Self {
            lib,
            device,
            shutdown_fn,
            get_util_fn,
            get_temp_fn,
            get_mem_fn,
        })
    }

    pub fn sample(&self) -> Option<GpuSample> {
        let mut util = NvmlUtilization::default();
        let mut temp: c_uint = 0;
        let mut mem = NvmlMemory::default();

        if unsafe { (self.get_util_fn)(self.device, &mut util) } != 0 {
            return None;
        }
        // NVML_TEMPERATURE_GPU == 0
        if unsafe { (self.get_temp_fn)(self.device, 0, &mut temp) } != 0 {
            return None;
        }
        if unsafe { (self.get_mem_fn)(self.device, &mut mem) } != 0 {
            return None;
        }

        Some(GpuSample {
            util_pct: util.gpu,
            temp_c: temp,
            mem_used_mib: mem.used / (1024 * 1024),
            mem_total_mib: mem.total / (1024 * 1024),
        })
    }
}

impl Drop for NvmlHandle {
    fn drop(&mut self) {
        unsafe {
            (self.shutdown_fn)();
            libc::dlclose(self.lib);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_gpu_classes_by_temp() {
        let ok = serde_json::from_str::<serde_json::Value>(
            &GpuSample {
                util_pct: 12,
                temp_c: 44,
                mem_used_mib: 900,
                mem_total_mib: 8188,
            }
            .to_waybar_json(),
        )
        .unwrap();
        assert_eq!(ok["class"], "");
        assert_eq!(ok["text"], "󰢮 12% 44°C");

        let warn = serde_json::from_str::<serde_json::Value>(
            &GpuSample {
                util_pct: 99,
                temp_c: 82,
                mem_used_mib: 4000,
                mem_total_mib: 8188,
            }
            .to_waybar_json(),
        )
        .unwrap();
        assert_eq!(warn["class"], "warning");

        let crit = serde_json::from_str::<serde_json::Value>(
            &GpuSample {
                util_pct: 99,
                temp_c: 86,
                mem_used_mib: 7000,
                mem_total_mib: 8188,
            }
            .to_waybar_json(),
        )
        .unwrap();
        assert_eq!(crit["class"], "critical");
    }
}
