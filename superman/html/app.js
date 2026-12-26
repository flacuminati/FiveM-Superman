'use strict';

const $ = (id) => document.getElementById(id);

/* ---------------------------------------------------------------- audio */
let context = null;
const buffers = new Map();      // name -> Promise<AudioBuffer|null>
const loops = new Map();        // key -> { name, volume, source, gain }
const shots = new Set();
let generation = 0;             // bumped by stopAll so late loads are dropped

function audio() {
    if (!context) context = new AudioContext();
    if (context.state === 'suspended') context.resume();
    return context;
}

function load(name) {
    if (!buffers.has(name)) {
        buffers.set(name, fetch(`sounds/${name}.wav`)
            .then((response) => response.arrayBuffer())
            .then((data) => audio().decodeAudioData(data))
            .catch(() => {
                buffers.delete(name);
                return null;
            }));
    }
    return buffers.get(name);
}

function createSource(buffer, volume, looped) {
    const ctx = audio();
    const source = ctx.createBufferSource();
    const gain = ctx.createGain();
    source.buffer = buffer;
    source.loop = looped;
    gain.gain.value = volume;
    source.connect(gain).connect(ctx.destination);
    source.start();
    return { source, gain };
}

async function playOnce(name, volume) {
    const started = generation;
    const buffer = await load(name);
    if (!buffer || started !== generation || shots.size >= 32) return;
    const shot = createSource(buffer, volume, false);
    shots.add(shot);
    shot.source.onended = () => shots.delete(shot);
}

function fadeOut(entry) {
    if (!entry.source) return;
    const now = audio().currentTime;
    entry.gain.gain.setTargetAtTime(0, now, 0.05);
    entry.source.stop(now + 0.25);
}

function stopLoop(key) {
    const entry = loops.get(key);
    if (!entry) return;
    loops.delete(key);
    fadeOut(entry);
}

async function setLoop(key, name, volume) {
    const current = loops.get(key);
    if (current && current.name === name) {
        current.volume = volume;
        if (current.gain) current.gain.gain.setTargetAtTime(volume, audio().currentTime, 0.05);
        return;
    }
    stopLoop(key);
    const entry = { name, volume, source: null, gain: null };
    loops.set(key, entry);
    const buffer = await load(name);
    if (!buffer || loops.get(key) !== entry) return;
    const made = createSource(buffer, entry.volume, true);
    entry.source = made.source;
    entry.gain = made.gain;
}

function stopAll() {
    generation += 1;
    Array.from(loops.keys()).forEach(stopLoop);
    shots.forEach((shot) => shot.source.stop());
    shots.clear();
}

/* ----------------------------------------------------------------- dial */
const canvas = $('dial-canvas');
const g = canvas.getContext('2d');
const art = new Image();
const FROM = 145 * Math.PI / 180;
const SWEEP = 250 * Math.PI / 180;
const BLUE = [78, 142, 233];
const GOLD = [240, 198, 92];
const RED = [232, 75, 80];
let targetSpeed = 0;
let shownSpeed = 0;
let mph = false;
let animating = false;
let lastFrame = 0;

art.onload = () => drawDial();
art.src = 'img/speed_dial2.png';

function shade(t) {
    const [a, b, k] = t < 0.55 ? [BLUE, GOLD, t / 0.55] : [GOLD, RED, (t - 0.55) / 0.45];
    return `rgb(${a.map((v, i) => Math.round(v + (b[i] - v) * k)).join(',')})`;
}

// The art is a sheet: face (0), km/h labels (360), mph labels (720), digits (row 360).
function drawDial() {
    g.clearRect(0, 0, 360, 360);
    if (!art.complete || !art.naturalWidth) return;
    g.drawImage(art, 0, 0, 360, 360, 0, 0, 360, 360);

    const full = mph ? 1200 : 2400;
    const k = Math.max(0, Math.min(1, shownSpeed / full));
    g.save();
    g.translate(180, 180);
    g.scale(1.5, 1.5);
    g.lineCap = 'round';
    g.lineWidth = 5;
    const steps = Math.ceil(k * 45);
    for (let i = 0; i < steps; i += 1) {
        g.strokeStyle = shade((i + 0.5) / steps);
        g.beginPath();
        g.arc(0, 0, 92, FROM + SWEEP * k * i / steps, FROM + SWEEP * k * (i + 1) / steps);
        g.stroke();
    }
    g.rotate(FROM + SWEEP * k);
    g.fillStyle = '#f0c65c';
    g.beginPath();
    g.moveTo(0, 4);
    g.lineTo(74, 0);
    g.lineTo(0, -4);
    g.closePath();
    g.fill();
    g.restore();

    g.drawImage(art, mph ? 720 : 360, 0, 360, 360, 0, 0, 360, 360);
    const digits = String(Math.round(shownSpeed));
    for (let i = 0; i < digits.length; i += 1) {
        const x = 180 + ((i - (digits.length - 1) / 2) * 22 - 13) * 1.5;
        g.drawImage(art, Number(digits[i]) * 39, 360, 39, 60, x, 180 - 27 * 1.5, 39, 60);
    }
}

// Eases the needle between the 10 Hz updates and stops once it has arrived.
function animate(time) {
    const dt = Math.min(50, time - lastFrame);
    lastFrame = time;
    shownSpeed += (targetSpeed - shownSpeed) * (1 - Math.exp(-dt / 90));
    const done = Math.abs(targetSpeed - shownSpeed) < 0.5;
    if (done) shownSpeed = targetSpeed;
    drawDial();
    if (done) animating = false;
    else requestAnimationFrame(animate);
}

function setSpeed(speed, useMph) {
    targetSpeed = speed;
    mph = useMph;
    if (animating) return;
    animating = true;
    lastFrame = performance.now();
    requestAnimationFrame(animate);
}

/* ------------------------------------------------------------------ hud */
const LASERS = ['burn', 'slice', 'blast', 'headshot', 'burn_slice'];
let heatMode = null;
let laserTimer = 0;
let flashTimer = 0;

const show = (id, visible) => $(id).classList.toggle('hidden', !visible);

function showLaser(mode) {
    const name = LASERS[mode - 1];
    if (!name) return;
    const img = $('laser-name');
    img.src = `img/lasermode_${name}.png`;
    img.classList.remove('hidden');
    img.style.opacity = '1';
    clearTimeout(laserTimer);
    laserTimer = setTimeout(() => { img.style.opacity = '0'; }, 1800);
}

function update(data) {
    show('hud', data.show);

    const cross = $('crosshair');
    cross.classList.toggle('hidden', !data.crosshair);
    if (data.crosshair) {
        const colour = { blue: 'blue', yellow: 'yellow', red: 'red' }[data.crosshair] || 'blue';
        cross.src = `img/hair_${colour}.png`;
        cross.classList.toggle('active', colour !== 'blue');
    }

    show('dial', data.dial);
    if (data.dial) setSpeed(data.speed, data.mph);
    else shownSpeed = targetSpeed = 0;
    $('mode').textContent = data.mode === 'ground' ? '' : data.mode;

    show('hp', data.hp >= 0);
    if (data.hp >= 0) {
        $('hp-fill').style.width = `${Math.max(0, Math.min(100, 100 * data.hp / data.hpMax))}%`;
        $('hp-value').textContent = data.hp.toLocaleString('en-US');
    }

    show('charge', data.charge > 0);
    $('charge-fill').style.width = `${data.charge * 100}%`;
    $('charge-tint').style.opacity = String(data.charge * 0.18);

    if (heatMode !== null && heatMode !== data.heatMode) showLaser(data.heatMode);
    heatMode = data.heatMode;

    show('freelook', data.freelook);
}

function hide() {
    show('hud', false);
    show('crosshair', false);
    show('laser-name', false);
    $('charge-tint').style.opacity = '0';
    heatMode = null;
    shownSpeed = targetSpeed = 0;
}

function flash(data) {
    const el = $('flash');
    clearTimeout(flashTimer);
    el.style.transition = 'none';
    el.style.background = `rgb(${Number(data.r)}, ${Number(data.g)}, ${Number(data.b)})`;
    el.style.opacity = String(data.a);
    void el.offsetWidth;    // apply the start value before fading
    el.style.transition = `opacity ${Number(data.ms)}ms linear`;
    flashTimer = setTimeout(() => { el.style.opacity = '0'; }, 16);
}

window.addEventListener('message', (event) => {
    const data = event.data || {};
    switch (data.type) {
        case 'sound': playOnce(data.name, data.volume); break;
        case 'loop': setLoop(data.key, data.name, data.volume); break;
        case 'loopStop': stopLoop(data.key); break;
        case 'stopAll': stopAll(); break;
        case 'state': update(data); break;
        case 'hide': hide(); break;
        case 'flash': flash(data); break;
        default: break;
    }
});
