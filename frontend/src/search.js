// Zero-dependency Pigeonhole Bigram-Bitset + 32-bit Myers Bit-Parallel Fuzzy Search.
// Replaces Fuse.js with flat typed arrays and O(1) direct-indexed bigram bitsets.
// Supports typos (threshold 0.34), Cyrillic <-> Latin transliteration, keyboard layout
// flips (йцукен <-> qwerty), multi-word AND queries, and exact substring boosts.

const ALPHABET = 69;
const BIGRAM_SLOTS = ALPHABET * ALPHABET; // 4,761 direct slots (zero hashing)

const RU = 'йцукенгшщзхъфывапролджэячсмитьбю';
const EN = "qwertyuiop[]asdfghjkl;'zxcvbnm,.";
const RU_TO_EN = new Map([...RU].map((c, i) => [c, EN[i]]));
const EN_TO_RU = new Map([...EN].map((c, i) => [c, RU[i]]));

// Cyrillic а..я (bytes 0x80..0x9F) -> Latin ASCII bytes
const CYR_LAT = [
  [97], [98], [118], [103], [100], [101], [122, 104], [122],
  [105], [105], [107], [108], [109], [110], [111], [112],
  [114], [115], [116], [117], [102], [104], [116, 115], [99, 104],
  [115, 104], [115, 104, 99, 104], [], [121], [], [101], [121, 117], [121, 97],
];

// Latin-1 Supplement (0x00C0..0x00FF) -> folded ASCII base byte
const LATIN1_FOLD = new Uint8Array([
  97, 97, 97, 97, 97, 97, 97, 99, 101, 101, 101, 101, 105, 105, 105, 105,
  100, 110, 111, 111, 111, 111, 111, 0, 111, 117, 117, 117, 117, 121, 112, 115,
  97, 97, 97, 97, 97, 97, 97, 99, 101, 101, 101, 101, 105, 105, 105, 105,
  100, 110, 111, 111, 111, 111, 111, 0, 111, 117, 117, 117, 117, 121, 112, 121,
]);

const SYM = new Uint8Array(256);
const BIT_LO = new Uint32Array(256);
const BIT_HI = new Uint32Array(256);

for (let c = 97; c <= 122; c++) {
  SYM[c] = c - 96;
  BIT_LO[c] = (1 << (c - 97)) >>> 0;
}
for (let c = 48; c <= 57; c++) {
  SYM[c] = 27 + (c - 48);
  if (c <= 53) BIT_LO[c] = (1 << (26 + c - 48)) >>> 0;
  else BIT_HI[c] = (1 << (c - 54)) >>> 0;
}
for (let idx = 0; idx < 32; idx++) {
  SYM[128 + idx] = 37 + idx;
  let b = idx;
  if (idx === 9) b = 8;
  else if (idx === 26 || idx === 28) b = 27;
  else if (idx === 29) b = 5;
  else b = idx < 9 ? idx : idx < 26 ? idx - 1 : idx === 27 ? 25 : idx === 30 ? 26 : 27;
  BIT_HI[128 + idx] = (1 << (4 + (b & 27))) >>> 0;
}

function popcnt32(x) {
  x = x - ((x >>> 1) & 0x55555555);
  x = (x & 0x33333333) + ((x >>> 2) & 0x33333333);
  return (((x + (x >>> 4)) & 0x0f0f0f0f) * 0x01010101) >>> 24;
}

function foldString(str, rawOut, latOut) {
  let rawLen = 0;
  let latLen = 0;
  let rLo = 0;
  let rHi = 0;
  let lLo = 0;
  let lHi = 0;
  let needSpace = false;
  let lastLat = 0;
  const maxR = rawOut.length - 4;
  const maxL = latOut.length - 8;
  const n = str.length;
  for (let i = 0; i < n && rawLen < maxR && latLen < maxL; i++) {
    const ch = str.charCodeAt(i);
    let b = 0;
    if (ch >= 65 && ch <= 90) b = ch + 32;
    else if ((ch >= 97 && ch <= 122) || (ch >= 48 && ch <= 57)) b = ch;
    else if (ch >= 0x0410 && ch <= 0x042f) b = 128 + (ch - 0x0410);
    else if (ch >= 0x0430 && ch <= 0x044f) b = 128 + (ch - 0x0430);
    else if (ch === 0x0401 || ch === 0x0451) b = 128 + 5;
    else if (ch >= 0x00c0 && ch <= 0x00ff) {
      b = LATIN1_FOLD[ch - 0x00c0];
      if (!b) {
        needSpace = true;
        continue;
      }
    } else {
      needSpace = true;
      continue;
    }

    if (needSpace && rawLen > 0) {
      rawOut[rawLen++] = 32;
      latOut[latLen++] = 32;
      lastLat = 32;
    }
    needSpace = false;
    rawOut[rawLen++] = b;
    rLo |= BIT_LO[b];
    rHi |= BIT_HI[b];
    if (b >= 128) {
      const m = CYR_LAT[b - 128];
      for (let k = 0; k < m.length; k++) {
        let lb = m[k];
        if (lb === 121 && (lastLat === 97 || lastLat === 101 || lastLat === 111)) lb = 105;
        latOut[latLen++] = lb;
        lLo |= BIT_LO[lb];
        lHi |= BIT_HI[lb];
        lastLat = lb;
      }
    } else {
      let lb = b;
      if (lb === 121 && (lastLat === 97 || lastLat === 101 || lastLat === 111)) lb = 105;
      latOut[latLen++] = lb;
      lLo |= BIT_LO[lb];
      lHi |= BIT_HI[lb];
      lastLat = lb;
    }
  }
  return { rawLen, latLen, rLo: rLo >>> 0, rHi: rHi >>> 0, lLo: lLo >>> 0, lHi: lHi >>> 0 };
}

function flipKeyboard(s, map) {
  let out = '';
  const low = s.toLowerCase();
  for (let i = 0; i < low.length; i++) out += map.get(low[i]) ?? low[i];
  return out;
}

function containsBytes(arena, off, len, needle, nLen) {
  if (nLen === 0) return true;
  if (nLen > len) return false;
  const first = needle[0];
  const last = needle[nLen - 1];
  const end = off + len - nLen;
  for (let i = off; i <= end; i++) {
    if (arena[i] === first && arena[i + nLen - 1] === last) {
      let k = 1;
      while (k < nLen - 1 && arena[i + k] === needle[k]) k++;
      if (k >= nLen - 1) return true;
    }
  }
  return false;
}

function myers32(arena, off, len, peq, m, maxErr) {
  let pv = -1;
  let mv = 0;
  const highBit = 1 << (m - 1);
  let score = m;
  let best = m;
  const end = off + len;
  for (let i = off; i < end; i++) {
    const eq = peq[arena[i]];
    const xv = eq | mv;
    const xh = ((((eq & pv) + pv) | 0) ^ pv) | eq;
    let ph = mv | ~(xh | pv);
    let mh = pv & xh;
    if (ph & highBit) score++;
    else if (mh & highBit) {
      score--;
      if (score < best) {
        best = score;
        if (best === 0) return 0;
      }
    }
    ph <<= 1;
    mh <<= 1;
    pv = mh | ~(xv | ph);
    mv = ph & xv;
  }
  return best <= maxErr ? best : 9999;
}

export function makeSearch(tracks) {
  const n = tracks.length;
  const bw = Math.max(1, (n + 31) >>> 5);
  let built = false;
  let rawOff, rawLen, latOff, latLen, rLo, rHi, lLo, lHi, rawArena, latArena;
  let bigramSlot, bitsetPool, unigramBits, candBits, pieceBits;
  let bestScores, wordMarks, wordScratch;
  let markGen = 1;
  const peq = new Int32Array(256);
  const tmpR = new Uint8Array(1024);
  const tmpL = new Uint8Array(2048);
  const touched = [];
  const wordMatches = new Map();

  function ensureBuilt() {
    if (built) return;
    built = true;
    rawOff = new Uint32Array(n);
    rawLen = new Uint16Array(n);
    latOff = new Uint32Array(n);
    latLen = new Uint16Array(n);
    rLo = new Uint32Array(n);
    rHi = new Uint32Array(n);
    lLo = new Uint32Array(n);
    lHi = new Uint32Array(n);
    bestScores = new Float64Array(n);
    bestScores.fill(1e9);
    wordMarks = new Uint32Array(n);
    wordScratch = new Float64Array(n);
    candBits = new Uint32Array(bw);
    pieceBits = new Uint32Array(bw);
    bigramSlot = new Int32Array(BIGRAM_SLOTS);
    bigramSlot.fill(-1);
    unigramBits = new Uint32Array(ALPHABET * bw);

    let poolCap = Math.max(256, 1600 * bw);
    bitsetPool = new Uint32Array(poolCap);
    let poolSize = 0;

    let rCap = Math.max(256, n * 48);
    let lCap = Math.max(256, n * 56);
    rawArena = new Uint8Array(rCap);
    latArena = new Uint8Array(lCap);
    let rPos = 0;
    let lPos = 0;

    function indexStream(arena, start, end, docIdx) {
      const wIdx = docIdx >>> 5;
      const bit = (1 << (docIdx & 31)) >>> 0;
      let prev = 0;
      for (let i = start; i < end; i++) {
        const s = SYM[arena[i]];
        if (s !== 0) {
          unigramBits[s * bw + wIdx] |= bit;
          if (prev !== 0) {
            const key = prev * ALPHABET + s;
            let slot = bigramSlot[key];
            if (slot < 0) {
              if (poolSize + bw > poolCap) {
                poolCap *= 2;
                const nextPool = new Uint32Array(poolCap);
                nextPool.set(bitsetPool);
                bitsetPool = nextPool;
              }
              slot = poolSize;
              bigramSlot[key] = slot;
              poolSize += bw;
            }
            bitsetPool[slot + wIdx] |= bit;
          }
        }
        prev = s;
      }
    }

    for (let i = 0; i < n; i++) {
      const t = tracks[i];
      const f = foldString(`${t.title || ''} ${t.artist || ''}`, tmpR, tmpL);
      if (rPos + f.rawLen > rCap) {
        rCap = Math.max(rCap * 2, rPos + f.rawLen + 256);
        const nr = new Uint8Array(rCap);
        nr.set(rawArena);
        rawArena = nr;
      }
      if (lPos + f.latLen > lCap) {
        lCap = Math.max(lCap * 2, lPos + f.latLen + 256);
        const nl = new Uint8Array(lCap);
        nl.set(latArena);
        latArena = nl;
      }
      rawOff[i] = rPos;
      rawLen[i] = f.rawLen;
      latOff[i] = lPos;
      latLen[i] = f.latLen;
      rawArena.set(tmpR.subarray(0, f.rawLen), rPos);
      latArena.set(tmpL.subarray(0, f.latLen), lPos);
      indexStream(rawArena, rPos, rPos + f.rawLen, i);
      indexStream(latArena, lPos, lPos + f.latLen, i);
      rPos += f.rawLen;
      lPos += f.latLen;
      rLo[i] = f.rLo;
      rHi[i] = f.rHi;
      lLo[i] = f.lLo;
      lHi[i] = f.lHi;
    }
  }

  function buildCandidates(word, m, maxErr) {
    if (m === 3 && maxErr === 1) {
      const s0 = SYM[word[0]];
      const s1 = SYM[word[1]];
      const s2 = SYM[word[2]];
      if (!s0 || !s1 || !s2) return false;
      const o0 = s0 * bw;
      const o1 = s1 * bw;
      const o2 = s2 * bw;
      let any = 0;
      for (let w = 0; w < bw; w++) {
        const u0 = unigramBits[o0 + w];
        const u1 = unigramBits[o1 + w];
        const u2 = unigramBits[o2 + w];
        const v = (u0 & u1) | (u1 & u2) | (u0 & u2);
        candBits[w] = v;
        any |= v;
      }
      return any !== 0;
    }

    const pieces = maxErr + 1;
    candBits.fill(0);
    let any = 0;
    for (let p = 0; p < pieces; p++) {
      const pStart = Math.floor((p * m) / pieces);
      const pEnd = Math.floor(((p + 1) * m) / pieces);
      const pLen = pEnd - pStart;
      if (pLen <= 0) continue;
      if (pLen === 1) {
        const s = SYM[word[pStart]];
        if (!s) continue;
        const uOff = s * bw;
        for (let w = 0; w < bw; w++) {
          const v = unigramBits[uOff + w];
          candBits[w] |= v;
          any |= v;
        }
      } else {
        const slot0 = bigramSlot[SYM[word[pStart]] * ALPHABET + SYM[word[pStart + 1]]];
        if (slot0 < 0) continue;
        for (let w = 0; w < bw; w++) pieceBits[w] = bitsetPool[slot0 + w];
        let alive = true;
        for (let pos = pStart + 1; pos + 1 < pEnd; pos++) {
          const slot = bigramSlot[SYM[word[pos]] * ALPHABET + SYM[word[pos + 1]]];
          if (slot < 0) {
            alive = false;
            break;
          }
          let nz = 0;
          for (let w = 0; w < bw; w++) {
            const v = pieceBits[w] & bitsetPool[slot + w];
            pieceBits[w] = v;
            nz |= v;
          }
          if (nz === 0) {
            alive = false;
            break;
          }
        }
        if (alive) {
          for (let w = 0; w < bw; w++) {
            const v = pieceBits[w];
            candBits[w] |= v;
            any |= v;
          }
        }
      }
    }
    return any !== 0;
  }

  function matchWord(word) {
    let key = '';
    for (let i = 0; i < word.length; i++) key += String.fromCharCode(word[i]);
    if (wordMatches.has(key)) {
      const cached = wordMatches.get(key);
      wordMatches.delete(key);
      wordMatches.set(key, cached);
      return cached;
    }

    const m = Math.min(word.length, 31);
    const maxErr = m <= 2 ? 0 : Math.floor(m * 0.34);
    const invM = 1 / m;
    const hits = [];

    if (m === 1) {
      const s = SYM[word[0]];
      if (s !== 0) {
        const uOff = s * bw;
        for (let wIdx = 0; wIdx < bw; wIdx++) {
          let bits = unigramBits[uOff + wIdx];
          const base = wIdx << 5;
          while (bits !== 0) {
            const lsb = bits & -bits;
            const idx = base + (31 - Math.clz32(lsb));
            bits ^= lsb;
            if (idx >= n) break;
            hits.push(idx, 0);
          }
        }
      }
    } else if (buildCandidates(word, m, maxErr)) {
      let wLo = 0;
      let wHi = 0;
      for (let k = 0; k < m; k++) {
        const b = word[k];
        wLo |= BIT_LO[b];
        wHi |= BIT_HI[b];
        if (maxErr > 0) peq[b] |= 1 << k;
      }
      wLo >>>= 0;
      wHi >>>= 0;
      const isASCII = wHi >>> 4 === 0;

      if (maxErr === 0) {
        for (let wIdx = 0; wIdx < bw; wIdx++) {
          let bits = candBits[wIdx];
          const base = wIdx << 5;
          while (bits !== 0) {
            const lsb = bits & -bits;
            const i = base + (31 - Math.clz32(lsb));
            bits ^= lsb;
            if (i >= n) break;
            let ok = false;
            if (((rLo[i] & wLo) >>> 0) === wLo && ((rHi[i] & wHi) >>> 0) === wHi) {
              ok = containsBytes(rawArena, rawOff[i], rawLen[i], word, m);
            }
            if (!ok && isASCII && ((lLo[i] & wLo) >>> 0) === wLo && ((lHi[i] & wHi) >>> 0) === wHi) {
              ok = containsBytes(latArena, latOff[i], latLen[i], word, m);
            }
            if (ok) hits.push(i, 0);
          }
        }
      } else {
        for (let wIdx = 0; wIdx < bw; wIdx++) {
          let bits = candBits[wIdx];
          const base = wIdx << 5;
          while (bits !== 0) {
            const lsb = bits & -bits;
            const i = base + (31 - Math.clz32(lsb));
            bits ^= lsb;
            if (i >= n) break;
            let bestD = 9999;
            const missR = popcnt32(wLo & ~rLo[i]) + popcnt32(wHi & ~rHi[i]);
            if (missR <= maxErr) {
              if (missR === 0 && containsBytes(rawArena, rawOff[i], rawLen[i], word, m)) {
                bestD = 0;
              } else {
                bestD = myers32(rawArena, rawOff[i], rawLen[i], peq, m, maxErr);
              }
            }
            if (bestD > 0 && isASCII) {
              const missL = popcnt32(wLo & ~lLo[i]) + popcnt32(wHi & ~lHi[i]);
              if (missL <= maxErr) {
                if (missL === 0 && containsBytes(latArena, latOff[i], latLen[i], word, m)) {
                  bestD = 0;
                } else {
                  const ld = myers32(latArena, latOff[i], latLen[i], peq, m, Math.min(maxErr, bestD - 1));
                  if (ld < bestD) bestD = ld;
                }
              }
            }
            if (bestD <= maxErr) hits.push(i, bestD * invM);
          }
        }
        for (let k = 0; k < m; k++) peq[word[k]] = 0;
      }
    }

    if (wordMatches.size >= 48) wordMatches.delete(wordMatches.keys().next().value);
    wordMatches.set(key, hits);
    return hits;
  }

  return (query) => {
    const rawQuery = String(query || '');
    if (n === 0 || !rawQuery.trim()) return tracks;
    ensureBuilt();
    const qf = foldString(rawQuery, tmpR, tmpL);
    if (qf.rawLen === 0) return tracks;

    const normRaw = tmpR.slice(0, qf.rawLen);
    const normLat = tmpL.slice(0, qf.latLen);
    const nrLo = qf.rLo;
    const nrHi = qf.rHi;
    const nlLo = qf.lLo;
    const nlHi = qf.lHi;
    const singleRaw = normRaw.length === 1;
    const singleLat = normLat.length === 1;

    const variants = [];
    const seen = new Set();
    function pushVar(bytes) {
      if (!bytes.length) return;
      let key = '';
      for (let i = 0; i < bytes.length; i++) key += String.fromCharCode(bytes[i]);
      if (!seen.has(key)) {
        seen.add(key);
        variants.push(bytes);
      }
    }
    pushVar(normRaw);
    pushVar(normLat);
    for (const map of [RU_TO_EN, EN_TO_RU]) {
      const f = foldString(flipKeyboard(rawQuery, map), tmpR, tmpL);
      pushVar(tmpR.slice(0, f.rawLen));
      pushVar(tmpL.slice(0, f.latLen));
    }

    touched.length = 0;
    function record(idx, sc) {
      let boost = 0;
      if (
        ((rLo[idx] & nrLo) >>> 0) === nrLo &&
        ((rHi[idx] & nrHi) >>> 0) === nrHi &&
        (singleRaw || containsBytes(rawArena, rawOff[idx], rawLen[idx], normRaw, normRaw.length))
      ) {
        boost = -2;
      } else if (
        ((lLo[idx] & nlLo) >>> 0) === nlLo &&
        ((lHi[idx] & nlHi) >>> 0) === nlHi &&
        (singleLat || containsBytes(latArena, latOff[idx], latLen[idx], normLat, normLat.length))
      ) {
        boost = -1;
      }
      const val = boost + sc;
      if (bestScores[idx] >= 1e8) {
        bestScores[idx] = val;
        touched.push(idx);
      } else if (val < bestScores[idx]) {
        bestScores[idx] = val;
      }
    }

    for (let v = 0; v < variants.length; v++) {
      const cand = variants[v];
      const words = [];
      let ws = 0;
      for (let i = 0; i <= cand.length; i++) {
        if (i === cand.length || cand[i] === 32) {
          if (i > ws) words.push(cand.subarray(ws, i));
          ws = i + 1;
        }
      }
      if (!words.length) continue;
      if (words.length === 1) {
        const hits = matchWord(words[0]);
        for (let h = 0; h < hits.length; h += 2) record(hits[h], hits[h + 1]);
      } else {
        const sets = words.map(matchWord);
        if (sets.some((s) => s.length === 0)) continue;
        sets.sort((a, b) => a.length - b.length);
        markGen = (markGen + 1) >>> 0;
        if (markGen === 0) {
          wordMarks.fill(0);
          markGen = 1;
        }
        const g0 = markGen;
        const s0 = sets[0];
        let active = [];
        for (let h = 0; h < s0.length; h += 2) {
          const idx = s0[h];
          wordMarks[idx] = g0;
          wordScratch[idx] = s0[h + 1];
          active.push(idx);
        }
        for (let si = 1; si < sets.length; si++) {
          const prevG = markGen;
          markGen = (markGen + 1) >>> 0;
          const curG = markGen;
          const s = sets[si];
          const next = [];
          for (let h = 0; h < s.length; h += 2) {
            const idx = s[h];
            if (wordMarks[idx] === prevG) {
              wordMarks[idx] = curG;
              wordScratch[idx] += s[h + 1];
              next.push(idx);
            }
          }
          active = next;
          if (!active.length) break;
        }
        const inv = 1 / sets.length;
        for (let a = 0; a < active.length; a++) record(active[a], wordScratch[active[a]] * inv);
      }
    }

    touched.sort((a, b) => bestScores[a] - bestScores[b]);
    const out = new Array(touched.length);
    for (let i = 0; i < touched.length; i++) {
      const idx = touched[i];
      out[i] = tracks[idx];
      bestScores[idx] = 1e9;
    }
    return out;
  };
}
