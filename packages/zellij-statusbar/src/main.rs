use std::{collections::BTreeMap, time::Instant};

use statusbar::{Bar, Data, Effect};
use zellij_tile::{
    prelude::{
        ClientId, Event, EventContext, PipeMessage, RenderResponse, Slot, SlotId,
        ZellijSharedPlugin, register_shared_plugin,
    },
    shim::{
        focus_terminal_pane, get_plugin_ids, highlight_and_unhighlight_panes, list_clients,
        rebind_keys, request_permission, run_action, set_selectable, set_timeout, subscribe,
        switch_tab_to,
    },
};

// --- [DATA] ----------------------------------------------------------------------------

const DATA: &str = include_str!(env!("STATUSBAR_DATA"));

#[derive(Debug, Default)]
struct Shell(Option<Bar>);

register_shared_plugin!(Shell);

// --- [EFFECTS] -------------------------------------------------------------------------

fn execute(bar: &Bar, effects: Vec<Effect>) {
    for effect in effects {
        match effect {
            Effect::RequestPermissions(permissions) => request_permission(&permissions),
            Effect::Subscribe(events) => subscribe(&events),
            Effect::SetSelectable(selectable) => set_selectable(selectable),
            Effect::RebindNextKeys => {
                let rebinds = bar.data().next.rebinds(get_plugin_ids().plugin_id);
                rebind_keys(Vec::new(), rebinds, false);
            }
            Effect::ListClients => list_clients(),
            Effect::HighlightPanes {
                highlight,
                unhighlight,
            } => highlight_and_unhighlight_panes(highlight, unhighlight),
            Effect::SwitchTab(index) => switch_tab_to(index),
            Effect::RunAction(action) => run_action(*action, BTreeMap::new()),
            Effect::FocusTerminalPane(id) => focus_terminal_pane(id.0, false, false),
            Effect::SetTimeout(wait) => set_timeout(wait.as_secs_f64()),
        }
    }
}

// --- [PLUGIN] --------------------------------------------------------------------------

impl ZellijSharedPlugin for Shell {
    fn load(&mut self, _configuration: BTreeMap<String, String>) {
        match Data::decode(DATA) {
            Ok(data) => {
                let bar = Bar::new(data);
                let effects = bar.init_effects();
                execute(&bar, effects);
                self.0 = Some(bar);
            }
            Err(error) => eprintln!("statusbar: failed to decode embedded data: {error}"),
        }
    }

    fn slot_added(&mut self, slot: Slot) {
        if let Some(bar) = &mut self.0 {
            match bar.slot_added(&slot) {
                Ok(effects) => execute(bar, effects),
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
            let effects = bar.client_disconnected(client_id);
            execute(bar, effects);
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
            let line = bar.render(cols, slot_id, client_id);
            print!("{}", line.ansi());
        }
    }
}
