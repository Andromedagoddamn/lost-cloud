export function createWav(rate, seconds, frequency = 0) {
  const samples = rate * seconds;
  const wav = Buffer.alloc(44 + samples * 2);
  wav.write('RIFF', 0);
  wav.writeUInt32LE(wav.length - 8, 4);
  wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16);
  wav.writeUInt16LE(1, 20);
  wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(rate, 24);
  wav.writeUInt32LE(rate * 2, 28);
  wav.writeUInt16LE(2, 32);
  wav.writeUInt16LE(16, 34);
  wav.write('data', 36);
  wav.writeUInt32LE(samples * 2, 40);
  if (frequency) {
    for (let i = 0; i < samples; i++) {
      const sample = Math.sin((i * 2 * Math.PI * frequency) / rate);
      wav.writeInt16LE(Math.round(sample * 10000), 44 + i * 2);
    }
  }
  return wav;
}
