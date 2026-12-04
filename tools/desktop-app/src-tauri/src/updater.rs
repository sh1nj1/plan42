use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use serde::Deserialize;
use tauri::{AppHandle, Manager};
use tauri_plugin_dialog::{DialogExt, MessageDialogButtons, MessageDialogKind};
use tauri_plugin_updater::UpdaterExt;

const CHECK_INTERVAL: Duration = Duration::from_secs(6 * 60 * 60);

#[derive(Default)]
pub(crate) struct InstallState(Mutex<bool>);

impl InstallState {
    pub(crate) fn begin_proxy_setup(&self) -> Result<MutexGuard<'_, bool>, String> {
        let state = self.0.lock().unwrap();
        if *state {
            return Err(messages().installing);
        }
        Ok(state)
    }

    pub(crate) fn is_installing(&self) -> bool {
        // An in-flight proxy command can itself depend on the event loop.
        self.0.try_lock().is_ok_and(|state| *state)
    }

    fn set_installing(&self, installing: bool) {
        *self.0.lock().unwrap() = installing;
    }
}

pub(crate) fn register(app: &AppHandle) -> tauri::Result<()> {
    if app.config().plugins.0.contains_key("updater") {
        app.plugin(tauri_plugin_updater::Builder::new().build())?;
    }
    Ok(())
}

pub(crate) fn start(app: &AppHandle) {
    if super::packaged_resource_dir().is_none() || !app.config().plugins.0.contains_key("updater") {
        return;
    }
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        loop {
            if let Err(error) = check(&app).await {
                eprintln!("[desktop-updater] {error}");
            }
            tokio::time::sleep(CHECK_INTERVAL).await;
        }
    });
}

async fn check(app: &AppHandle) -> tauri_plugin_updater::Result<()> {
    let updater = app.updater_builder().build()?;
    let Ok(result) = tokio::time::timeout(Duration::from_secs(30), updater.check()).await else {
        eprintln!("[desktop-updater] update check timed out");
        return Ok(());
    };
    let Some(mut update) = result? else {
        return Ok(());
    };

    let copy = messages();
    let accepted = app
        .dialog()
        .message(copy.available.replace("{version}", &update.version))
        .title("Collavre Desktop")
        .buttons(MessageDialogButtons::OkCancelCustom(
            copy.install,
            copy.later,
        ))
        .blocking_show();
    if !accepted {
        return Ok(());
    }

    // Keep Rails and the proxy available while the archive downloads and verifies.
    update.timeout = Some(Duration::from_secs(30 * 60));
    let bytes = match update.download(|_, _| {}, || {}).await {
        Ok(bytes) => bytes,
        Err(error) => {
            show_error(app, &copy.download_error);
            return Err(error);
        }
    };

    let state = app.state::<InstallState>();
    state.set_installing(true);
    super::shutdown_sidecars(app);
    if let Err(error) = update.install(bytes) {
        eprintln!("[desktop-updater] install failed: {error}");
        show_error(app, &copy.install_error);
    }
    state.set_installing(false);
    app.request_restart();
    Ok(())
}

#[derive(Deserialize)]
struct Messages {
    available: String,
    install: String,
    later: String,
    download_error: String,
    install_error: String,
    installing: String,
}

fn messages() -> Messages {
    let locale = sys_locale::get_locale();
    messages_for(locale.as_deref())
}

fn messages_for(locale: Option<&str>) -> Messages {
    let korean = locale.and_then(|value| value.split(['-', '_']).next()) == Some("ko");
    let translation = if korean {
        include_str!("../locales/updater.ko.json")
    } else {
        include_str!("../locales/updater.en.json")
    };
    serde_json::from_str(translation).expect("valid updater messages")
}

fn show_error(app: &AppHandle, message: &str) {
    app.dialog()
        .message(message)
        .title("Collavre Desktop")
        .kind(MessageDialogKind::Error)
        .blocking_show();
}

#[cfg(test)]
mod tests {
    use super::{messages_for, InstallState};

    #[test]
    fn updater_messages_use_korean_or_fall_back_to_english() {
        assert_eq!(messages_for(Some("ko-KR")).later, "나중에");
        assert_eq!(messages_for(Some("en_US")).later, "Later");
        assert_eq!(messages_for(None).later, "Later");
    }

    #[test]
    fn proxy_setup_is_rejected_during_installation() {
        let state = InstallState::default();
        let setup = state.begin_proxy_setup().unwrap();
        assert!(!state.is_installing());
        drop(setup);
        state.set_installing(true);
        assert!(state.is_installing());
        assert!(state.begin_proxy_setup().is_err());
        state.set_installing(false);
        assert!(state.begin_proxy_setup().is_ok());
    }
}
