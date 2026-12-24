import './layout.css';
import './workspace.css';
import './report-layout.css';
import './settings.css';
import './market-layout.css';
import './observatory.css';
import './station-brief.css';
import './market-catalog.css';
import './theme.css';
import './select.css';
import './identity.css';
import './portfolio-backtest.css';
import './research-dock.css';
import './workspace-shell.css';
import './table-sort.css';
import './liquid-glass.css';
import './startup.css';
import './portfolio-optimization.css';
import './page-frame.css';
import './icon-system.css';
import './sidebar.css';
import './research-assistant.css';
import './data-sources-page.css';
import './evolution.css';
import './stock-capsules.css';
import {renderIcons} from './icons.js';
import {initTheme} from './theme.js';
import {identity, identityRequest, restoreSession} from './identity.js';
import { $ } from './dom.js';
import {globalDialogsTemplate} from './template-global-dialogs.js';

if (!document.getElementById('conversation')) (document.getElementById('workspace-shell') || document.body).insertAdjacentHTML('beforeend', globalDialogsTemplate);

const form = $('identity-form');
const guestKey = 'firewatch.guest';
const changeKey = 'firewatch.identity.changed';
let registering = false;
initTheme();
renderIcons(document);

function openLogin() {
  document.body.dataset.entry = 'login';
  document.body.setAttribute('aria-busy', 'false');
}

function clearStartupError() {
  $('startup-shell').dataset.error = 'false';
  $('startup-message').textContent = '正在恢复会话并准备工作台…';
  $('startup-error').hidden = true;
  $('startup-retry').hidden = true;
  document.body.setAttribute('aria-busy', 'true');
}

function showStartupError(error) {
  document.body.dataset.entry = 'loading';
  document.body.setAttribute('aria-busy', 'false');
  $('startup-shell').dataset.error = 'true';
  $('startup-message').textContent = '工作台暂时无法打开';
  $('startup-error').textContent = `${error.message || '初始化失败'} 请确认本地后端已启动，然后重试。`;
  $('startup-error').hidden = false;
  $('startup-retry').hidden = false;
}

function sessionChanged() {
  sessionStorage.removeItem(guestKey);
  localStorage.setItem(changeKey, crypto.randomUUID());
  location.reload();
}

function setMode(register) {
  registering = register;
  $('identity-register-fields').hidden = !register;
  $('identity-broker').required = register;
  $('identity-password').autocomplete = register ? 'new-password' : 'current-password';
  $('identity-title').textContent = register ? '创建用户' : '登录工作台';
  $('identity-context').textContent = register ? '创建本机用户，并为第一个证券账户命名。' : '使用本机用户管理证券账户、自选和研究记录。';
  $('identity-submit-label').textContent = register ? '注册并进入工作台' : '登录';
  if (register) $('identity-password').setAttribute('aria-describedby', 'identity-password-hint');
  else $('identity-password').removeAttribute('aria-describedby');
  $('identity-mode').textContent = register ? '已有用户？登录' : '注册新用户';
  $('identity-error').textContent = '';
  $('identity-username').focus();
}

async function start() {
  clearStartupError();
  try {
    await restoreSession();
    if (!identity && !sessionStorage.getItem(guestKey)) { openLogin(); return; }
    const {openLinkedView} = await import('./main.js');
    $('identity-user-label').textContent = identity?.username ?? '登录 / 注册';
    $('identity-user').title = identity ? '管理登录与证券账户' : '登录或注册用户';
    $('identity-logout').hidden = !identity;
    $('password-open').hidden = !identity;
    $('password-panel').hidden = true;
    $('password-open').setAttribute('aria-expanded', 'false');
    document.body.dataset.entry = 'workbench';
    document.body.setAttribute('aria-busy', 'false');
    openLinkedView();
    // Backend workspace sync runs after the skeleton is up; failures stay silent.
    const [{renderWorkspace}, {syncWorkspaceFromServer}, {applyWorkspaceSnapshot, workspace}] = await Promise.all([
      import('./navigation.js'), import('./workspace-sync.js'), import('./workspace-state.js'),
    ]);
    syncWorkspaceFromServer({
      getSnapshot: () => workspace,
      onApplied: (snapshot) => { applyWorkspaceSnapshot(snapshot); renderWorkspace(); },
    }).catch(() => {});
  } catch (error) {
    showStartupError(error);
  }
}

$('startup-retry').addEventListener('click', start);
$('identity-mode').addEventListener('click', () => setMode(!registering));
$('identity-show-password').addEventListener('click', event => {
  const field = $('identity-password');
  const visible = field.type === 'password';
  field.type = visible ? 'text' : 'password';
  event.currentTarget.setAttribute('aria-pressed', String(visible));
  event.currentTarget.title = visible ? '隐藏密码' : '显示密码';
});
$('identity-guest').addEventListener('click', async () => {
  sessionStorage.setItem(guestKey, '1');
  await start();
});
$('identity-user').addEventListener('click', () => {
  if (identity) $('accounts-open').click();
  else { sessionStorage.removeItem(guestKey); location.reload(); }
});
$('identity-logout').addEventListener('click', async () => {
  try { await identityRequest('logout', 'POST', {}); sessionChanged(); }
  catch (error) { $('account-error').textContent = error.message; }
});
$('password-open').addEventListener('click', () => {
  $('password-form').reset();
  $('password-status').textContent = '';
  $('password-status').dataset.ok = 'false';
  $('password-panel').hidden = false;
  $('password-open').setAttribute('aria-expanded', 'true');
  $('password-form').elements.previous.focus();
});
$('password-cancel').addEventListener('click', () => {
  $('password-status').textContent = '';
  $('password-panel').hidden = true;
  $('password-open').setAttribute('aria-expanded', 'false');
  $('password-open').focus();
});
$('password-form').addEventListener('submit', async event => {
  event.preventDefault();
  const control = event.submitter;
  control.disabled = true;
  const fields = event.currentTarget.elements;
  try {
    await identityRequest('password', 'PUT', {previous: fields.previous.value, password: fields.password.value});
    fields.previous.value = fields.password.value = '';
    sessionChanged();
    $('password-status').textContent = '密码已更新。';
    $('password-status').dataset.ok = 'true';
    $('password-open').focus();
  } catch (error) {
    $('password-status').textContent = error.message;
    $('password-status').dataset.ok = 'false';
  }
  finally { control.disabled = false; }
});
form.addEventListener('submit', async event => {
  event.preventDefault();
  const submit = $('identity-submit');
  if (submit.disabled) return;
  submit.disabled = true;
  $('identity-mode').disabled = true;
  $('identity-guest').disabled = true;
  $('identity-submit-label').textContent = registering ? '正在注册…' : '正在登录…';
  form.setAttribute('aria-busy', 'true');
  $('identity-error').textContent = '';
  try {
    const {username, password, broker} = form.elements;
    await identityRequest(registering ? 'register' : 'login', 'POST',
      {username: username.value.trim(), password: password.value, broker: broker.value.trim()});
    sessionChanged();
  } catch (error) { $('identity-error').textContent = error.message; }
  finally {
    submit.disabled = $('identity-mode').disabled = $('identity-guest').disabled = false;
    $('identity-submit-label').textContent = registering ? '注册并进入工作台' : '登录';
    form.removeAttribute('aria-busy');
  }
});
addEventListener('storage', event => { if (event.key === changeKey) location.reload(); });
addEventListener('pageshow', event => { if (event.persisted) location.reload(); });
start();
