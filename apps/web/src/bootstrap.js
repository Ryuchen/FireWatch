// Workspace bootstrap: mounts the static view templates, builds the workspace
// registry, wires lazy modules and shell events, then renders the initial view
// and starts the live feeds. Imported by main.js as the single entry point.
import './template-mount.js';
import * as navigation from './navigation.js';
import * as conversation from './research-conversation.js';
import * as run from './research-run.js';
import {createWorkspaceRegistry} from './workspace-registry.js';
import {bindLazyWorkspaces} from './lazy-workspaces.js';
import {bindShellEvents} from './shell-events.js';
import {enhanceSelectTriggers} from './select-control.js';
import {setMarket} from './market-scope.js';
import {workspace, accountReference, catalog} from './workspace-state.js';

export function openLinkedView() {
  if (location.hash === '#model-settings') navigation.openModelSettings();
  else if (location.hash === '#station-briefs') navigation.chooseView('briefs');
}

enhanceSelectTriggers();
setMarket(workspace.market);

const registry = createWorkspaceRegistry();
navigation.bindWorkspaceModules({
  workspaceShell: registry.workspaceShell,
  planEditor: registry.planEditor,
  tracking: registry.tracking,
  paper: registry.paper,
  modelSettings: registry.modelSettings,
  agentWorkbench: registry.agentWorkbench,
  stationBrief: registry.stationBrief,
  candidates: registry.candidates,
  marketOverview: registry.marketOverview,
  observatory: registry.observatory,
  stockDetail: registry.stockDetail,
  marketCatalog: registry.marketCatalog,
  researchSpace: registry.researchSpace,
  paperStrategies: registry.paperStrategies,
  accountReference,
  catalog,
});
bindLazyWorkspaces(registry);
bindShellEvents();

navigation.syncMarketControls();
navigation.renderWorkspace();
registry.modelSettings.refresh({automatic: false});
registry.agentWorkbench.refreshSkills();
registry.agentWorkbench.loadEditor();
if (navigation.activeView === 'overview') navigation.loadScene();
navigation.connectFeeds();
navigation.setPaused(workspace.paused);
if (navigation.activeView === 'overview') navigation.refreshOverviewLedger();
else registry.paper.refresh({quiet: true});