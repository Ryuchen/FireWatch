import {
  Activity, ArrowDown, ArrowLeft, ArrowRight, ArrowUp, ArrowUpRight, BookOpen, BookmarkCheck, BookmarkPlus, CalendarClock, ChevronDown, ChevronLeft, ChevronRight, CircleUserRound, CornerDownRight,
  Database, Download, Ellipsis, Eye, EyeOff, FileText, FileUp, GitFork, HardDrive, History, Layers3, ListFilter, Maximize2, MessagesSquare, Minus, Orbit, PanelLeft, PanelRight, Pause, Pencil, PieChart, Play, Plus,
  RadioTower, RotateCcw, ScanLine, Search, Settings2, SlidersHorizontal, Square, SquarePen, Telescope, Trash2, Wallet, Workflow, X, createIcons,
} from 'lucide';

const icons = {Activity, ArrowDown, ArrowLeft, ArrowRight, ArrowUp, ArrowUpRight, BookOpen, BookmarkCheck, BookmarkPlus, CalendarClock, ChevronDown, ChevronLeft, ChevronRight, CircleUserRound, CornerDownRight,
  Database, Download, Ellipsis, Eye, EyeOff, FileText, FileUp, GitFork, HardDrive, History, Layers3, ListFilter, Maximize2, MessagesSquare, Minus, Orbit, PanelLeft, PanelRight, Pause, Pencil, PieChart, Play, Plus,
  RadioTower, RotateCcw, ScanLine, Search, Settings2, SlidersHorizontal, Square, SquarePen, Telescope, Trash2, Wallet, Workflow, X};
export function renderIcons(root = document) {
  if (!root.querySelector('i[data-lucide]')) return;
  createIcons({root, icons, attrs: {'aria-hidden': 'true'}});
  // Quote updates add new controls. Leave already-rendered icons in place.
  for (const icon of root.querySelectorAll('svg[data-lucide]')) icon.removeAttribute('data-lucide');
}
