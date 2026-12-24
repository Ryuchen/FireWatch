// Mounts the static workspace view templates into #main before bootstrap runs.
// Each template is a plain HTML string; order matches the sidebar navigation.
import {overviewTemplate} from './template-overview.js';
import {station_briefsTemplate} from './template-station-briefs.js';
import {portfolio_backtestTemplate} from './template-portfolio-backtest.js';
import {detailTemplate} from './template-detail.js';
import {stocksTemplate} from './template-stocks.js';
import {researchTemplate} from './template-research.js';
import {mindTemplate} from './template-mind.js';
import {paperTemplate} from './template-paper.js';
import {skill_libraryTemplate} from './template-skill-library.js';
import {portfolio_optimizationTemplate} from './template-portfolio-optimization.js';
import {settingsTemplate} from './template-settings.js';
import {trackingTemplate} from './template-tracking.js';
import {data_sourcesTemplate} from './template-data-sources.js';
import {evolutionTemplate} from './template-evolution.js';
import {globalDialogsTemplate} from './template-global-dialogs.js';

const main = document.getElementById('main');
main.insertAdjacentHTML('beforeend', overviewTemplate);
main.insertAdjacentHTML('beforeend', station_briefsTemplate);
main.insertAdjacentHTML('beforeend', portfolio_backtestTemplate);
main.insertAdjacentHTML('beforeend', detailTemplate);
main.insertAdjacentHTML('beforeend', stocksTemplate);
main.insertAdjacentHTML('beforeend', researchTemplate);
main.insertAdjacentHTML('beforeend', mindTemplate);
main.insertAdjacentHTML('beforeend', paperTemplate);
main.insertAdjacentHTML('beforeend', skill_libraryTemplate);
main.insertAdjacentHTML('beforeend', portfolio_optimizationTemplate);
main.insertAdjacentHTML('beforeend', settingsTemplate);
main.insertAdjacentHTML('beforeend', trackingTemplate);
main.insertAdjacentHTML('beforeend', data_sourcesTemplate);
main.insertAdjacentHTML('beforeend', evolutionTemplate);
if (!document.getElementById('conversation')) document.getElementById('workspace-shell').insertAdjacentHTML('beforeend', globalDialogsTemplate);