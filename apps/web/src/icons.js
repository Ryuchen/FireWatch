import {
  Activity, ArrowDown, ArrowLeft, ArrowRight, ArrowUp, ArrowUpRight, BookOpen, BookmarkCheck,
  BookmarkPlus, CalendarClock, ChartPie, ChevronDown, ChevronLeft, ChevronRight, CircleUserRound, Clock, Copy,
  Database, Download, Ellipsis, Eye, EyeOff, FileText, FileUp, GitBranch, GitFork,
  HardDrive, HeartPulse, History, KeyRound, Layers, ListFilter, Maximize2, MessagesSquare, Minus, Monitor, Moon, Network, Palette, PanelLeft,
  PanelRight, Pause, Pencil, Play, Plus, RadioTower, RotateCcw, ScanLine,
  Search, Settings2, SlidersHorizontal, Square, SquarePen, Sun, Trash2, TrendingUp, Wallet, Workflow,
  X, createIcons,
} from 'lucide';

const icons = {
  Activity, ArrowDown, ArrowLeft, ArrowRight, ArrowUp, ArrowUpRight, BookOpen, BookmarkCheck,
  BookmarkPlus, CalendarClock, ChartPie, ChevronDown, ChevronLeft, ChevronRight, CircleUserRound, Clock, Copy,
  Database, Download, Ellipsis, Eye, EyeOff, FileText, FileUp, GitBranch, GitFork,
  HardDrive, HeartPulse, History, KeyRound, Layers, ListFilter, Maximize2, MessagesSquare, Minus, Monitor, Moon, Network, Palette, PanelLeft,
  PanelRight, Pause, Pencil, Play, Plus, RadioTower, RotateCcw, ScanLine,
  Search, Settings2, SlidersHorizontal, Square, SquarePen, Sun, Trash2, TrendingUp, Wallet, Workflow,
  X,
};

export function renderIcons(root = document) {
  if (!root.querySelector('i[data-lucide]')) return;
  createIcons({root, icons, attrs: {'aria-hidden': 'true', 'stroke-width': '1.75'}});
  // Quote updates add new controls. Leave already-rendered icons in place.
  for (const icon of root.querySelectorAll('svg[data-lucide]')) icon.removeAttribute('data-lucide');
}
