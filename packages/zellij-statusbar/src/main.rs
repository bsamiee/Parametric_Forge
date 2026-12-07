use std::{collections::BTreeMap, time::Instant};

use statusbar::{Effect, StatusBar};
use zellij_tile::{
    prelude::{
        ClientId, Event, EventContext, PipeMessage, RenderResponse, Slot, SlotId,
        ZellijSharedPlugin, actions::Action, register_shared_plugin,
    },
    shim::{
        focus_pane_with_id, get_plugin_ids, highlight_and_unhighlight_panes, list_clients,
        rebind_keys, request_permission, run_action, set_selectable, set_timeout, subscribe,
        switch_tab_to,
    },
};

// --- [CONSTANTS] -----------------------------------------------------------------------

const CONFIG: &str = include_str!(env!("STATUSBAR_CONFIG"));

// --- [OPERATIONS] ----------------------------------------------------------------------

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
            Effect::SwitchTab(index) => switch_tab_to(index),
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
    fn load(&mut self, _configuration: BTreeMap<String, String>) {
        match serde_json::from_str(CONFIG) {
            Ok(config) => {
                let bar = StatusBar::new(config);
                execute(&bar, bar.load());
                self.0 = Some(bar);
            }
            Err(error) => eprintln!("statusbar: failed to decode embedded config: {error}"),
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
        let Some(bar) = &mut self.0 else {
            return RenderResponse::Nothing;
        };
        let outcome = bar.pipe(&message, context);
        execute(bar, outcome.effects);
        outcome.render
    }

    fn render(&mut self, _rows: usize, cols: usize, slot_id: SlotId, client_id: ClientId) {
        if let Some(bar) = &mut self.0 {
            print!("{}", bar.render(cols, slot_id, client_id).ansi());
        }
    }
}
