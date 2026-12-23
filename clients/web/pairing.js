// The pairing link and its QR code, made on this page. Nothing here is sent anywhere.
// The link carries a one-time code, so it must never be logged or put in a request address.
globalThis.sparkPairing = (() => {
  const local = host => ["127.0.0.1", "localhost", "[::1]"].includes(host);

  /** Addresses a phone can use: those the service names, or this page's own public address. */
  function addresses(ticket, page) {
    if (Array.isArray(ticket.at) && typeof ticket.cert === "string") return ticket.at.slice(0, 4);
    return page.protocol === "https:" && !local(page.hostname) ? [page.origin] : [];
  }

  function link(ticket, service, at) {
    const content = { spark: 1, service, at };
    if (ticket.cert) content.cert = ticket.cert;
    content.code = ticket.pairing;
    const bytes = new TextEncoder().encode(JSON.stringify(content));
    const base64 = btoa(String.fromCharCode(...bytes));
    return "spark2://pair?d=" + base64.replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
  }

  // QR code model 2, byte mode, error correction level L. The two tables come from ISO/IEC 18004.
  const checkBytes = [7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28];
  const blockCount = [1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8];

  function capacity(version) {
    let modules = (16 * version + 128) * version + 64;
    if (version > 1) {
      const aligned = Math.floor(version / 7) + 2;
      modules -= (25 * aligned - 10) * aligned - 55;
      if (version > 6) modules -= 36;
    }
    return Math.floor(modules / 8);
  }

  function multiply(a, b) {
    let product = 0;
    for (let bit = 7; bit >= 0; bit--) {
      product = (product << 1) ^ ((product >> 7) * 0x11d);
      if (b >> bit & 1) product ^= a;
    }
    return product;
  }

  function divisor(degree) {
    const result = new Array(degree).fill(0);
    result[degree - 1] = 1;
    let root = 1;
    for (let i = 0; i < degree; i++) {
      for (let j = 0; j < degree; j++) {
        result[j] = multiply(result[j], root) ^ (result[j + 1] ?? 0);
      }
      root = multiply(root, 2);
    }
    return result;
  }

  function remainder(data, by) {
    const result = new Array(by.length).fill(0);
    for (const byte of data) {
      const factor = byte ^ result.shift();
      result.push(0);
      by.forEach((value, i) => { result[i] ^= multiply(value, factor); });
    }
    return result;
  }

  function codewords(bytes, version) {
    const total = capacity(version), blocks = blockCount[version - 1], check = checkBytes[version - 1];
    const room = total - blocks * check;
    const bits = [];
    const put = (value, length) => { for (let i = length - 1; i >= 0; i--) bits.push(value >> i & 1); };
    put(4, 4);
    put(bytes.length, version < 10 ? 8 : 16);
    for (const byte of bytes) put(byte, 8);
    put(0, Math.min(4, room * 8 - bits.length));
    while (bits.length % 8) bits.push(0);
    const data = [];
    for (let i = 0; i < bits.length; i += 8) data.push(bits.slice(i, i + 8).reduce((a, b) => a << 1 | b));
    for (let pad = 0xec; data.length < room; pad ^= 0xec ^ 0x11) data.push(pad);

    const short = blocks - total % blocks, size = Math.floor(total / blocks) - check;
    const by = divisor(check), parts = [];
    for (let i = 0, at = 0; i < blocks; i++) {
      const part = data.slice(at, at += size + (i < short ? 0 : 1));
      parts.push({ part, check: remainder(part, by) });
    }
    const result = [];
    for (let i = 0; i <= size; i++) for (const { part } of parts) if (i < part.length) result.push(part[i]);
    for (let i = 0; i < check; i++) for (const block of parts) result.push(block.check[i]);
    return result;
  }

  const masks = [
    (x, y) => (x + y) % 2 === 0, (x, y) => y % 2 === 0, x => x % 3 === 0, (x, y) => (x + y) % 3 === 0,
    (x, y) => (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0, (x, y) => x * y % 2 + x * y % 3 === 0,
    (x, y) => (x * y % 2 + x * y % 3) % 2 === 0, (x, y) => ((x + y) % 2 + x * y % 3) % 2 === 0
  ];

  function penalty(grid) {
    const size = grid.length;
    let score = 0, dark = 0;
    const finder = "10111010000", mirrored = "00001011101";
    for (const turn of [false, true]) {
      for (let y = 0; y < size; y++) {
        let line = "";
        for (let x = 0; x < size; x++) line += (turn ? grid[x][y] : grid[y][x]) ? 1 : 0;
        for (const run of line.match(/0{5,}|1{5,}/g) ?? []) score += run.length - 2;
        for (let x = 0; x + 11 <= size; x++) {
          const piece = line.slice(x, x + 11);
          if (piece === finder || piece === mirrored) score += 40;
        }
        if (!turn) dark += line.replaceAll("0", "").length;
      }
    }
    for (let y = 1; y < size; y++) {
      for (let x = 1; x < size; x++) {
        if (grid[y][x] === grid[y - 1][x] && grid[y][x] === grid[y][x - 1] && grid[y][x] === grid[y - 1][x - 1]) score += 3;
      }
    }
    return score + 10 * Math.floor(Math.abs(dark * 20 - size * size * 10) / (size * size));
  }

  /** Rows of true (dark) and false (light) modules, without the quiet zone. */
  function matrix(text) {
    const bytes = new TextEncoder().encode(text);
    let version = 1;
    while (bytes.length + (version < 10 ? 2 : 3) > capacity(version) - blockCount[version - 1] * checkBytes[version - 1]) {
      if (++version > checkBytes.length) throw new RangeError("too long for a QR code");
    }
    const size = version * 4 + 17;
    const grid = Array.from({ length: size }, () => new Array(size).fill(false));
    const fixed = Array.from({ length: size }, () => new Array(size).fill(false));
    const set = (x, y, dark) => {
      if (x < 0 || y < 0 || x >= size || y >= size) return;
      grid[y][x] = Boolean(dark);
      fixed[y][x] = true;
    };
    for (let i = 0; i < size; i++) { set(6, i, i % 2 === 0); set(i, 6, i % 2 === 0); }
    for (const [cx, cy] of [[3, 3], [size - 4, 3], [3, size - 4]]) {
      for (let dy = -4; dy <= 4; dy++) for (let dx = -4; dx <= 4; dx++) {
        const ring = Math.max(Math.abs(dx), Math.abs(dy));
        set(cx + dx, cy + dy, ring !== 2 && ring !== 4);
      }
    }
    if (version > 1) {
      const count = Math.floor(version / 7) + 2;
      const step = Math.ceil((version * 4 + 4) / (count * 2 - 2)) * 2;
      const spots = [6];
      for (let i = count - 2; i >= 0; i--) spots.push(size - 7 - i * step);
      for (const cx of spots) for (const cy of spots) {
        if ((cx === 6 && cy === 6) || (cx === 6 && cy === size - 7) || (cx === size - 7 && cy === 6)) continue;
        for (let dy = -2; dy <= 2; dy++) for (let dx = -2; dx <= 2; dx++) {
          set(cx + dx, cy + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1);
        }
      }
    }
    if (version > 6) {
      let rest = version;
      for (let i = 0; i < 12; i++) rest = rest << 1 ^ (rest >> 11) * 0x1f25;
      const bits = version << 12 | rest;
      for (let i = 0; i < 18; i++) {
        const a = size - 11 + i % 3, b = Math.floor(i / 3);
        set(a, b, bits >> i & 1);
        set(b, a, bits >> i & 1);
      }
    }
    const format = mask => {
      const data = 1 << 3 | mask;
      let rest = data;
      for (let i = 0; i < 10; i++) rest = rest << 1 ^ (rest >> 9) * 0x537;
      const bits = (data << 10 | rest) ^ 0x5412;
      const bit = i => bits >> i & 1;
      for (let i = 0; i < 6; i++) set(8, i, bit(i));
      set(8, 7, bit(6)); set(8, 8, bit(7)); set(7, 8, bit(8));
      for (let i = 9; i < 15; i++) set(14 - i, 8, bit(i));
      for (let i = 0; i < 8; i++) set(size - 1 - i, 8, bit(i));
      for (let i = 8; i < 15; i++) set(8, size - 15 + i, bit(i));
      set(8, size - 8, true);
    };
    format(0);
    const words = codewords(bytes, version);
    let at = 0;
    for (let right = size - 1; right > 0; right -= 2) {
      if (right === 6) right = 5;
      const up = (right + 1 & 2) === 0;
      for (let i = 0; i < size; i++) for (const x of [right, right - 1]) {
        const y = up ? size - 1 - i : i;
        if (fixed[y][x]) continue;
        grid[y][x] = Boolean(words[at >> 3] >> (7 - (at & 7)) & 1);
        at++;
      }
    }
    const flip = mask => {
      for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) {
        if (!fixed[y][x] && masks[mask](x, y)) grid[y][x] = !grid[y][x];
      }
    };
    let best = 0, lowest = Infinity;
    for (let mask = 0; mask < 8; mask++) {
      flip(mask); format(mask);
      const score = penalty(grid);
      if (score < lowest) [best, lowest] = [mask, score];
      flip(mask);
    }
    flip(best); format(best);
    return grid;
  }

  /** Always dark on white: cameras need the contrast in every theme. Attributes only, because the page forbids inline styles. */
  function svg(text, label) {
    const rows = matrix(text), size = rows.length + 8;
    const path = rows.flatMap((row, y) => row.map((dark, x) => dark ? `M${x + 4} ${y + 4}h1v1h-1z` : "")).join("");
    return `<svg class="pairing-qr" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${size} ${size}" shape-rendering="crispEdges" role="img" aria-label="${label}">` +
      `<rect width="${size}" height="${size}" fill="#fff"/><path fill="#000" d="${path}"/></svg>`;
  }

  return { addresses, link, matrix, svg };
})();
