import assert from 'node:assert/strict';
import test from 'node:test';
import {latestWindow, panWindow, resizeWindow, zoomWindow} from '../src/chart-window.js';

test('latest selects the requested number of bars or the full available series', () => {
  assert.deepEqual(latestWindow(100, 45), {start: 55, end: 100});
  assert.deepEqual(latestWindow(100, 0), {start: 0, end: 100});
  assert.deepEqual(latestWindow(3, 45), {start: 0, end: 3});
  assert.deepEqual(latestWindow(0, 45), {start: 0, end: 0});
});

test('panning keeps the number of visible bars at either end of the series', () => {
  const view = {start: 60, end: 80};
  assert.deepEqual(panWindow(100, view, -15), {start: 45, end: 65});
  assert.deepEqual(panWindow(100, view, -100), {start: 0, end: 20});
  assert.deepEqual(panWindow(100, view, 100), {start: 80, end: 100});
});

test('zooming keeps the anchored bar in place within the available bounds', () => {
  const view = {start: 25, end: 65};
  assert.deepEqual(zoomWindow(100, view, .5, .25), {start: 30, end: 50});
  assert.deepEqual(zoomWindow(100, view, .5, 1), {start: 45, end: 65});
  assert.deepEqual(zoomWindow(100, view, .01), {start: 43, end: 48});
  assert.deepEqual(zoomWindow(100, view, 20), {start: 0, end: 100});
  assert.deepEqual(zoomWindow(3, latestWindow(3, 0), .1), {start: 0, end: 3});
});

test('resizing either navigator edge preserves the other edge and at least five bars', () => {
  const view = {start: 40, end: 80};
  assert.deepEqual(resizeWindow(100, view, 'start', 0), {start: 0, end: 80});
  assert.deepEqual(resizeWindow(100, view, 'start', 80), {start: 75, end: 80});
  assert.deepEqual(resizeWindow(100, view, 'end', 40), {start: 40, end: 45});
  assert.deepEqual(resizeWindow(100, view, 'end', 101), {start: 40, end: 100});
});
