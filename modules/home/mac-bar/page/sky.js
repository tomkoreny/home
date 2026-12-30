"use strict";

// The wallpaper of the Linux desktop (modules/home/sky-wallpaper) on the main
// display: its pictures and its shaders, which default.nix puts into SHADERS.
// The sums below are those of its shell.qml; change the two together.
//
// The landscape is drawn once for each change of the sun or the weather and
// then costs nothing. Petals, rain and snow move only on an empty workspace,
// where they can be seen.
const bar = (() => {
  const $ = id => document.getElementById(id);
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  const failed = error => window.webkit?.messageHandlers.bar?.postMessage({ type: "log", text: String(error?.message ?? error) });
  addEventListener("error", event => failed(event));

  /* ---- Sun and weather ---- */
  const HOUR = 3600000;
  let report = null;
  let preview = null; // {weather, minutes} for a look at another sky
  let open = false; // the visible workspace is empty
  let lowPower = false;

  // Solar altitude over Prague. The day count starts at noon UTC on 1 January 2000.
  function sunHeight(time) {
    const rad = Math.PI / 180;
    const d = time / 86400000 - 10957.5;
    const g = (357.529 + 0.98560028 * d) * rad;
    const tilt = 23.439 * rad;
    const lon = (280.459 + 0.98564736 * d + 1.915 * Math.sin(g) + 0.02 * Math.sin(2 * g)) * rad;
    const ascension = Math.atan2(Math.cos(tilt) * Math.sin(lon), Math.cos(lon));
    const declination = Math.asin(Math.sin(tilt) * Math.sin(lon));
    const hour = (18.697374558 + 24.06570982441908 * d) * 15 * rad + 14.43 * rad - ascension;
    const lat = 50.08 * rad;
    return Math.asin(Math.sin(lat) * Math.sin(declination) + Math.cos(lat) * Math.cos(declination) * Math.cos(hour)) / rad;
  }

  function sun() {
    const time = preview ? new Date().setHours(0, preview.minutes, 0, 0) : Date.now();
    const altitude = sunHeight(time);
    const ease = (low, high) => {
      const t = Math.max(0, Math.min(1, (altitude - low) / (high - low)));
      return t * t * (3 - 2 * t);
    };
    return { day: ease(1, 8), dusk: ease(-10, -2), light: ease(-9, 5), dimming: 0.12 + 0.25 * ease(0, 8) };
  }

  function kindOf(code) {
    if (code <= 1) return "clear";
    if (code === 2) return "partly";
    if (code === 3) return "cloudy";
    if (code <= 48) return "fog";
    if (code <= 57) return "drizzle";
    if (code <= 67 || (code >= 80 && code <= 82)) return "rain";
    return code <= 86 ? "snow" : "storm";
  }

  const CALM = { cover: 0, ground: 0, rain: 0, snow: 0, white: 0, fog: 0, storm: 0, wind: 10 };
  const PRESETS = {
    clear: {}, partly: { cover: 0.45 }, cloudy: { cover: 1 }, drizzle: { cover: 1, ground: 1, rain: 0.35 },
    rain: { cover: 1, ground: 1, rain: 1, wind: 16 }, storm: { cover: 1, ground: 1, rain: 1.8, storm: 1, wind: 42 },
    snow: { cover: 1, ground: 0.6, snow: 1, white: 1, wind: 8 }, settled: { white: 1 }, fog: { cover: 0.85, ground: 0.2, fog: 1, wind: 3 },
  };
  function aim() {
    if (preview) return { ...CALM, ...PRESETS[preview.weather] };
    if (!report || Date.now() - report.updatedAt > 3 * HOUR) return CALM;
    return {
      ...CALM, ...PRESETS[kindOf(report.code)],
      // Wind is named after where it comes from. A west wind blows right.
      wind: -Math.sin(report.windDirection * Math.PI / 180) * report.windSpeed,
      white: Number(report.snowDepth >= 0.01),
    };
  }
  const weather = { ...CALM };
  let changing = false;
  function drift(step) {
    const target = aim();
    changing = false;
    for (const key in target) {
      const gap = target[key] - weather[key];
      if (step === null || Math.abs(gap) < 0.002) {
        weather[key] = target[key];
      } else {
        weather[key] += gap * step * (key === "white" ? 0.6 : 1.3);
        changing = true;
      }
    }
  }

  /* ---- Drawing ---- */
  function program(gl, vertex, fragment) {
    const made = gl.createProgram();
    for (const [type, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      gl.attachShader(made, shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader));
    }
    gl.linkProgram(made);
    if (!gl.getProgramParameter(made, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(made));
    gl.useProgram(made);
    gl.bindBuffer(gl.UNIFORM_BUFFER, gl.createBuffer());
    gl.bindBufferBase(gl.UNIFORM_BUFFER, 0, gl.getParameter(gl.UNIFORM_BUFFER_BINDING));
    gl.uniformBlockBinding(made, gl.getUniformBlockIndex(made, "buf"), 0);
    return made;
  }
  // The graphics card can take a context away, for example when the Mac sleeps.
  // It is empty when it comes back, so both parts then start over.
  function watch(canvas, forget) {
    const state = { lost: false };
    canvas.addEventListener("webglcontextlost", event => {
      event.preventDefault();
      state.lost = true;
      forget();
    });
    canvas.addEventListener("webglcontextrestored", () => {
      state.lost = false;
      update();
    });
    return state;
  }
  function fit(canvas) {
    const width = Math.round(canvas.clientWidth * devicePixelRatio);
    const height = Math.round(canvas.clientHeight * devicePixelRatio);
    if (canvas.width === width && canvas.height === height) return false;
    canvas.width = width;
    canvas.height = height;
    return true;
  }

  // The landscape: up to seven pictures mixed into one.
  const land = (() => {
    // The order of the samplers in landscape.frag.
    const SCENES = [["clearDay", "day"], ["clearDusk", "dusk"], ["clearNight", "night"], ["rainDay", "wet-day"], ["rainNight", "wet-night"], ["whiteDay", "snow-day"], ["whiteNight", "snow-night"]];
    const FILL = `#version 300 es
      uniform vec2 crop;
      out vec2 qt_TexCoord0;
      void main() {
        vec2 uv = vec2(gl_VertexID & 1, gl_VertexID >> 1);
        qt_TexCoord0 = 0.5 + (uv - 0.5) * crop;
        gl_Position = vec4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
      }`;
    const canvas = $("land");
    const textures = new Map(); // scene -> its texture, or a promise of it
    let gl = null;
    let cropping = null;
    let drawn = "";
    let ratio = 16 / 9;
    const context = watch(canvas, () => {
      gl = null;
      drawn = "";
      textures.clear();
    });

    function start() {
      gl = canvas.getContext("webgl2", { alpha: false, antialias: false, depth: false, powerPreference: "low-power" });
      if (!gl) {
        context.lost = true; // the system's wallpaper stays in view
        throw new Error("No WebGL 2 for the wallpaper");
      }
      const made = program(gl, FILL, SHADERS.landscape);
      SCENES.forEach(([name], unit) => gl.uniform1i(gl.getUniformLocation(made, name), unit));
      cropping = gl.getUniformLocation(made, "crop");
    }

    async function load(scene) {
      const image = new Image();
      image.src = `scenes/centre-${scene}.jpg`;
      await image.decode();
      ratio = image.naturalWidth / image.naturalHeight;
      const texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGB8, gl.RGB, gl.UNSIGNED_BYTE, image);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      textures.set(scene, texture);
    }

    function needed({ day, dusk, light }) {
      const { cover, ground, white, snow } = weather;
      const snowOnly = white === 1 && Math.max(cover, snow) === 1;
      const dry = !snowOnly && (cover < 1 || ground < 1);
      const wet = !snowOnly && cover > 0;
      return {
        "day": dry && day > 0, "dusk": dry && day < 1 && dusk > 0, "night": dry && dusk < 1,
        "wet-day": wet && light > 0, "wet-night": wet && light < 1,
        "snow-day": white > 0 && light > 0, "snow-night": white > 0 && light < 1,
      };
    }

    async function draw() {
      if (!gl && !context.lost) start();
      if (!canvas.clientWidth || context.lost) return;
      const now = sun();
      const { cover, ground, white, snow } = weather;
      const values = [now.day, now.dusk, now.light, now.dimming, cover, ground, white, Math.max(cover, snow)].map(value => Math.round(value * 500) / 500);
      const text = `${values} ${canvas.clientWidth}x${canvas.clientHeight}@${devicePixelRatio}`;
      if (text === drawn) return;
      const wanted = needed(now);
      const missing = SCENES.map(([, scene]) => scene).filter(scene => wanted[scene] && !(textures.get(scene) instanceof WebGLTexture));
      if (missing.length) {
        for (const scene of missing) if (!textures.has(scene)) textures.set(scene, load(scene).catch(error => { textures.delete(scene); throw error; }));
        await Promise.all(missing.map(scene => textures.get(scene)));
        return draw(); // the sky may have moved on meanwhile
      }
      drawn = text;
      fit(canvas);
      gl.viewport(0, 0, canvas.width, canvas.height);
      const shape = canvas.width / canvas.height;
      gl.uniform2f(cropping, Math.min(1, shape / ratio), Math.min(1, ratio / shape));
      SCENES.forEach(([, scene], unit) => {
        gl.activeTexture(gl.TEXTURE0 + unit);
        gl.bindTexture(gl.TEXTURE_2D, wanted[scene] ? textures.get(scene) : null);
      });
      // The block of landscape.frag in std140: matrix, opacity, sun, weather, pavement.
      const block = new Float32Array(32);
      block[16] = 1;
      block.set(values, 20);
      block.set([0.74, 0.84], 28);
      gl.bufferData(gl.UNIFORM_BUFFER, block, gl.DYNAMIC_DRAW);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      canvas.classList.add("ready");
      // What is behind the bar. Must follow the drawing at once: the canvas
      // does not keep its pixels.
      behind = new Uint8Array(canvas.width * 4);
      gl.readPixels(0, canvas.height - Math.round(canvas.height / 60), canvas.width, 1, gl.RGBA, gl.UNSIGNED_BYTE, behind);
      placeGlass();
      // Kept while the next change is near: at dusk, or while weather comes in.
      const settled = !changing && [now.day, now.dusk, now.light].every(value => value === 0 || value === 1);
      for (const [scene, texture] of textures) {
        if (!(texture instanceof WebGLTexture) || (wanted[scene] && !settled)) continue;
        gl.deleteTexture(texture);
        textures.delete(scene);
      }
    }
    return { draw };
  })();

  // What falls and drifts. One Field of Weather.qml after another.
  const air = (() => {
    const canvas = $("air");
    const MOST = 480;
    let gl = null;
    let elapsed = 0;
    let travel = 0;
    let gust = 0;
    let bolt = 0;
    let nextBolt = 0;
    const context = watch(canvas, () => { gl = null; });

    function start() {
      gl = canvas.getContext("webgl2", { premultipliedAlpha: true, antialias: false, depth: false, powerPreference: "low-power" });
      if (!gl) return void (context.lost = true);
      const made = program(gl, SHADERS.weatherVertex, SHADERS.weatherFragment);
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      const place = gl.getAttribLocation(made, "qt_MultiTexCoord0");
      gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
      gl.enableVertexAttribArray(place);
      gl.vertexAttribPointer(place, 2, gl.FLOAT, false, 0, 0);
    }
    const grids = new Map(); // capacity -> the grid Qt Quick would make, as one strip
    function grid(capacity) {
      if (!grids.has(capacity)) {
        const columns = 4 * capacity;
        const points = new Float32Array(4 * columns);
        for (let column = 0; column < columns; column++) points.set([column / (columns - 1), 0, column / (columns - 1), 1], 4 * column);
        grids.set(capacity, points);
      }
      return grids.get(capacity);
    }
    const colour = hex => [1, 3, 5].map(at => parseInt(hex.slice(at, at + 2), 16) / 255);

    function field({ kind, capacity, amount, hue, opacity = 1, box }) {
      if (amount <= 0.01 || opacity <= 0.01) return;
      const width = canvas.clientWidth;
      const height = canvas.clientHeight;
      const [x, y, w, h] = box ?? [0, 0, width, height];
      const points = grid(capacity);
      gl.bufferData(gl.ARRAY_BUFFER, points, gl.STATIC_DRAW);
      const block = new Float32Array(36);
      block.set([2 / width, 0, 0, 0, 0, -2 / height, 0, 0, 0, 0, 1, 0, 2 * x / width - 1, 1 - 2 * y / height, 0, 1]);
      block[16] = opacity;
      block.set([elapsed, travel, gust, weather.wind], 20);
      block.set([...hue, 1], 24);
      block.set([w, h, kind, capacity, amount, sun().light, 0, 0.83], 28);
      gl.bufferData(gl.UNIFORM_BUFFER, block, gl.DYNAMIC_DRAW);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, points.length / 2);
    }

    return {
      draw(step) {
        if (!gl && !context.lost) start();
        if (context.lost) return;
        elapsed += step;
        travel += step * weather.wind;
        gust += step * Math.abs(weather.wind);
        if (weather.storm > 0.5 && elapsed > nextBolt) {
          if (nextBolt > 0) bolt = 1;
          nextBolt = elapsed + 7 + Math.random() * 8;
        } else if (weather.storm <= 0.5) {
          nextBolt = 0;
        }
        bolt = Math.max(0, bolt - step * 1.6);
        $("flash").hidden = !bolt;
        $("flash").style.opacity = 0.3 * bolt * bolt;

        fit(canvas);
        gl.viewport(0, 0, canvas.width, canvas.height);
        gl.clear(gl.COLOR_BUFFER_BIT);
        const { light, dusk } = sun();
        const water = colour(light > 0.4 ? "#dfe7f5" : "#aebbe6");
        const width = 2 * canvas.clientWidth;
        const height = width * 1296 / 4608;
        field({ kind: 0, capacity: 14, amount: 14, opacity: weather.fog, hue: mist(light).map(part => part / 255), box: [-width / 4, (canvas.clientHeight - height) / 2, width, height] });
        field({ kind: 1, capacity: 420, amount: 230 * weather.rain, hue: water });
        field({ kind: 2, capacity: 46, amount: 46 * Math.min(1, weather.rain), hue: water });
        field({ kind: 3, capacity: MOST, amount: MOST * weather.snow, hue: colour(light > 0.4 ? "#ffffff" : "#d5dcf5") });
        field({ kind: 4, capacity: 26, amount: 26 * (1 - 0.6 * Math.min(1, weather.rain)) * (1 - weather.snow), hue: colour(dusk < 0.5 ? "#e58bb0" : "#f7a3b5") });
      },
      show(shown) {
        canvas.hidden = !shown;
        if (!shown) $("flash").hidden = true;
      },
    };
  })();
  const mist = light => [70 + 140 * light, 72 + 143 * light, 100 + 122 * light];

  /* ---- The glass of the bar's capsules ---- */
  let capsules = [];
  let behind = null; // a row of pixels at the height of the bar

  // From 0 to 1, along a capsule.
  function brightness(x, width) {
    const scale = behind.length / 4 / innerWidth;
    const end = Math.min(behind.length / 4, Math.ceil((x + width) * scale));
    let sum = 0, count = 0;
    for (let at = Math.max(0, Math.floor(x * scale)); at < end; at += 4, count++) {
      sum += 0.3 * behind[at * 4] + 0.59 * behind[at * 4 + 1] + 0.11 * behind[at * 4 + 2];
    }
    return count ? sum / count / 255 : 0.5;
  }
  function placeGlass() {
    const home = $("glass");
    while (home.children.length < capsules.length) home.append(document.createElement("div"));
    while (home.children.length > capsules.length) home.lastChild.remove();
    capsules.forEach(({ x, y, width, height, radius }, index) => {
      const sky = behind ? `;--sky:${brightness(x, width).toFixed(2)}` : "";
      home.children[index].style.cssText = `left:${x}px;top:${y}px;width:${width}px;height:${height}px;border-radius:${radius}px${sky}`;
    });
  }

  function drawFog() {
    $("fog").hidden = weather.fog <= 0.01;
    $("fog").style.opacity = weather.fog;
    $("fog").style.setProperty("--mist", mist(sun().light).map(Math.round).join(" "));
  }

  /* ---- When ---- */
  let frames = 0;
  let last = 0;
  function frame() {
    const now = performance.now();
    const step = Math.min(0.05, (now - last) / 1000);
    last = now;
    if (changing) {
      drift(step);
      drawFog();
      land.draw().catch(failed);
    }
    air.draw(step);
  }
  function update() {
    const moving = open && !still.matches && !lowPower;
    // Unseen, the weather changes at once.
    if (moving) changing = Object.entries(aim()).some(([key, value]) => Math.abs(value - weather[key]) >= 0.002);
    else drift(null);
    drawFog();
    land.draw().catch(failed);
    air.show(moving);
    if (moving && !frames) {
      last = performance.now();
      frames = setInterval(frame, 33);
    } else if (!moving && frames) {
      clearInterval(frames);
      frames = 0;
    }
  }
  still.addEventListener("change", update);
  addEventListener("resize", update);
  setInterval(update, 60000);

  return {
    receive(line) {
      const message = JSON.parse(line);
      if (message.widget === "clock") report = message.panel?.weather ?? null;
      else if (message.widget === "spaces") open = (message.bar?.spaces ?? []).some(space => space.visible && !space.apps.length);
      else return;
      update();
    },
    // Sent again after the Mac wakes, when the sun has moved on.
    screen(measures) {
      lowPower = !!measures.lowPower;
      update();
    },
    // Where the strip's capsules are, for each frame in which they move.
    glass(rects) {
      capsules = rects;
      placeGlass();
    },
    // For a look at another sky: bar.preview("rain", 22 * 60), and bar.preview() for the real one.
    preview(kind, minutes) {
      preview = kind ? { weather: kind, minutes } : null;
      update();
    },
    // Without the seconds the weather takes to come in, for a picture of it.
    settle() {
      drift(null);
      drawFog();
      return land.draw();
    },
  };
})();

window.webkit?.messageHandlers.bar?.postMessage({ type: "ready" });
