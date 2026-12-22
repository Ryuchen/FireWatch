import {
  Activity, ArrowDown, ArrowLeft, ArrowRight, ArrowUp, ArrowUpRight, BookOpen, BookmarkCheck,
  BookmarkPlus, CalendarClock, ChartPie, ChevronDown, ChevronLeft, ChevronRight, CircleUserRound, Clock, Copy,
  Database, Download, Ellipsis, Eye, EyeOff, FileText, FileUp, GitFork,
  HardDrive, History, Layers, ListFilter, Maximize2, MessagesSquare, Minus, Monitor, Moon, Palette, PanelLeft,
  PanelRight, Pause, Pencil, Play, Plus, RadioTower, RotateCcw, ScanLine,
  Search, Settings2, SlidersHorizontal, Square, SquarePen, Sun, Trash2, Wallet, Workflow,
  X, createIcons,
} from 'lucide';

const icons = {
  Activity, ArrowDown, ArrowLeft, ArrowRight, ArrowUp, ArrowUpRight, BookOpen, BookmarkCheck,
  BookmarkPlus, CalendarClock, ChartPie, ChevronDown, ChevronLeft, ChevronRight, CircleUserRound, Clock, Copy,
  Database, Download, Ellipsis, Eye, EyeOff, FileText, FileUp, GitFork,
  HardDrive, History, Layers, ListFilter, Maximize2, MessagesSquare, Minus, Monitor, Moon, Palette, PanelLeft,
  PanelRight, Pause, Pencil, Play, Plus, RadioTower, RotateCcw, ScanLine,
  Search, Settings2, SlidersHorizontal, Square, SquarePen, Sun, Trash2, Wallet, Workflow,
  X,
};

export function renderIcons(root = document) {
  if (!root.querySelector('i[data-lucide]')) return;
  createIcons({root, icons, attrs: {'aria-hidden': 'true', 'stroke-width': '1.75'}});
  // Quote updates add new controls. Leave already-rendered icons in place.
  for (const icon of root.querySelectorAll('svg[data-lucide]')) icon.removeAttribute('data-lucide');
}
