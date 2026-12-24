// Thin entry shell: the workspace bootstrap owns all wiring. Kept minimal so
// the first-screen bundle stays small and the module graph stays auditable.
import './bootstrap.js';
export {openLinkedView} from './bootstrap.js';