// Lazy workspace bootstrap: registers the lazy module loaders with navigation
// and wires the mind-reader toggle. The static templates are already mounted at
// startup, so lazy loading only defers JavaScript behavior, never the layout.
import {$} from './dom.js';
import * as navigation from './navigation.js';

export function bindLazyWorkspaces(registry) {
  navigation.workspaceModules.mindDeps = registry.mindDeps;
  navigation.workspaceModules.portfolioDeps = registry.portfolioDeps;
  navigation.workspaceModules.evolutionDeps = registry.evolutionDeps;
  navigation.workspaceModules.planEditor = registry.planEditor;
  navigation.workspaceModules.skills = registry.skills;
  navigation.workspaceModules.screeningDraft = registry.screeningDraft;
  navigation.workspaceModules.defaultPlan = registry.defaultPlan;
  navigation.workspaceModules.thread = registry.thread;
  navigation.workspaceModules.selectedMarket = registry.selectedMarket;
  navigation.workspaceModules.composerScope = registry.composerScope;
  navigation.workspaceModules.setChartDraft = registry.setChartDraft;
  navigation.workspaceModules.setPageDraft = registry.setPageDraft;
  navigation.workspaceModules.renderThreads = registry.renderThreads;
  navigation.workspaceModules.researchViewer = registry.researchViewer;
  navigation.workspaceModules.followingLatest = true;

  const readerToggle = $('mind-reader-toggle');
  readerToggle.addEventListener('click', () => {
    const visible = readerToggle.getAttribute('aria-pressed') !== 'true';
    readerToggle.setAttribute('aria-pressed', String(visible));
    $('workspace-shell').classList.toggle('mind-hide-reader', !visible);
  });
}