use std::{borrow::Cow, collections::BTreeMap, time::Instant};

use statusbar::{Config, Effect, StatusBar};
use zellij_tile::{
    prelude::{
        ClientId, Event, EventContext, PipeMessage, PluginCommand, RenderResponse, Slot, SlotId,
        ZellijSharedPlugin, actions::Action, register_shared_plugin,
    },
    shim::{
        Message, focus_pane_with_id, get_plugin_ids, highlight_and_unhighlight_panes, list_clients,
        object_to_stdout, plugin_api::plugin_command::ProtobufPluginCommand, rebind_keys,
        request_permission, run_action, set_selectable, set_timeout, subscribe,
    },
};

// --- [OPERATIONS] ----------------------------------------------------------------------

// The v0.46.1 host implements SwitchTabToId, but zellij-tile omits its safe shim.
#[cfg_attr(
    target_arch = "wasm32",
    expect(unsafe_code, reason = "Zellij's native plugin command ABI")
)]
fn switch_tab_to_id(tab_id: u64) {
    #[cfg(target_arch = "wasm32")]
    #[link(wasm_import_module = "zellij")]
    unsafe extern "C" {
        fn host_run_plugin_command();
    }

    match ProtobufPluginCommand::try_from(PluginCommand::SwitchTabToId(tab_id)) {
        Ok(command) => {
            object_to_stdout(&command.encode_to_vec());
            // SAFETY: the Zellij host consumes this protobuf command from plugin stdout.
            #[cfg(target_arch = "wasm32")]
            unsafe {
                host_run_plugin_command();
            }
        }
        Err(error) => eprintln!("statusbar: failed to encode tab switch: {error}"),
    }
}

fn execute(bar: &StatusBar, effects: impl IntoIterator<Item = Effect>) {
    for effect in effects {
        match effect {
            Effect::RequestPermissions(permissions) => request_permission(&permissions),
            Effect::Subscribe(events) => subscribe(&events),
            Effect::Unselectable => set_selectable(false),
            Effect::RebindNextKeys => {
                let rebinds = bar.config().next.rebinds(get_plugin_ids().plugin_id);
                rebind_keys(Vec::new(), rebinds, false);
            }
            Effect::ListClients => list_clients(),
            Effect::HighlightPanes {
                highlight,
                unhighlight,
            } => highlight_and_unhighlight_panes(highlight, unhighlight),
            Effect::SwitchTab(id) => switch_tab_to_id(id),
            Effect::ToggleSessionCard => run_action(Action::ToggleSessionCard, BTreeMap::new()),
            Effect::FocusPane(id) => focus_pane_with_id(id, false, false),
            Effect::SetTimeout(wait) => set_timeout(wait.as_secs_f64()),
        }
    }
}

// --- [COMPOSITION] ---------------------------------------------------------------------

#[derive(Debug, Default)]
struct Plugin(Option<StatusBar>);

register_shared_plugin!(Plugin);

impl ZellijSharedPlugin for Plugin {
    fn load(&mut self, configuration: BTreeMap<String, String>) {
        match configuration
            .get("settings")
            .ok_or(Cow::Borrowed("missing `settings` plugin configuration"))
            .and_then(|raw| {
                Config::from_json(raw).map_err(|error| {
                    Cow::Owned(format!("failed to decode settings config: {error}"))
                })
            }) {
            Ok(config) => {
                let bar = StatusBar::new(config);
                execute(&bar, bar.load());
                self.0 = Some(bar);
            }
            Err(error) => eprintln!("statusbar: {error}"),
        }
    }

    fn slot_added(&mut self, slot: Slot) {
        if let Some(bar) = &mut self.0 {
            match bar.slot_added(&slot) {
                Ok(effect) => execute(bar, effect),
                Err(error) => eprintln!("statusbar: {error}"),
            }
        }
    }

    fn slot_removed(&mut self, slot_id: SlotId) {
        if let Some(bar) = &mut self.0 {
            bar.slot_removed(slot_id);
        }
    }

    fn client_disconnected(&mut self, client_id: ClientId) {
        if let Some(bar) = &mut self.0 {
            let effect = bar.client_disconnected(client_id);
            execute(bar, effect);
        }
    }

    fn update(&mut self, event: Event, context: EventContext) -> RenderResponse {
        let Some(bar) = &mut self.0 else {
            return RenderResponse::Nothing;
        };
        let outcome = bar.update(event, context, Instant::now());
        execute(bar, outcome.effects);
        outcome.render
    }

    fn pipe(&mut self, message: PipeMessage, context: EventContext) -> RenderResponse {
        let Some(bar) = &self.0 else {
            return RenderResponse::Nothing;
        };
        let outcome = bar.pipe(&message, context);
        execute(bar, outcome.effects);
        outcome.render
    }

    fn render(&mut self, _rows: usize, cols: usize, slot_id: SlotId, client_id: ClientId) {
        if let Some(bar) = &mut self.0
            && let Some(line) = bar.render(cols, slot_id, client_id)
        {
            print!("{}", line.ansi());
        }
    }
}
