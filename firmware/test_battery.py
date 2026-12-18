"""Run with python3 firmware/test_battery.py (requires a C++ compiler)."""
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).parent / "src/main.cpp").read_text()
functions = source[source.index("int readPower(uint8_t reg) {"):source.index("bool disableStatusLed() {")]
check = r"""
#include <cassert>
#include <cstdint>
#include <vector>
uint32_t now = 0;
uint32_t millis() { return now; }
struct { void println(const char*) {} } Serial;
struct {
  uint8_t registers[0x15] = {};
  int reads = 0, writes = 0;
  bool broken = false;
  std::vector<uint8_t> bytes;
  void beginTransmission(uint8_t address) { assert(address == 0x6A); bytes.clear(); }
  void write(uint8_t byte) { bytes.push_back(byte); }
  int endTransmission(bool stop = true) {
    assert(bytes[0] < 0x15 && bytes.size() == (stop ? 2 : 1));
    if (broken) return 1;
    if (stop) { registers[bytes[0]] = bytes[1]; ++writes; }
    return 0;
  }
  int requestFrom(uint8_t address, uint8_t size) { assert(address == 0x6A && size == 1); ++reads; return 1; }
  int read() { return registers[bytes[0]]; }
} Wire;
""" + functions + r"""
int main() {
  // Every other bit of REG03 survives both directions.
  for (int value = 0; value < 256; ++value) {
    Wire.registers[0x03] = value;
    assert(setBatteryFitted(false) && Wire.registers[0x03] == (value & ~0x10));
    assert(Wire.registers[0x00] == 0x12 && Wire.registers[0x0D] == 0x8D);
    Wire.registers[0x03] = value;
    assert(setBatteryFitted(true) && Wire.registers[0x03] == (value | 0x10));
    assert(Wire.registers[0x00] == 0x48 && Wire.registers[0x0D] == 0x13);
  }
  Wire.broken = true; Wire.writes = 0;
  assert(!setBatteryFitted(false) && Wire.writes == 0);
  Wire.broken = false;

  // Boot: charging off, then nothing is read before 30 s.
  Wire.registers[0x03] = 0x1A; Wire.registers[0x0E] = 0x5F;
  assert(setBatteryFitted(false));
  Wire.reads = 0;
  for (now = 0; now < 30000; now += 25) detectBattery();
  assert(Wire.reads == 0);

  // Empty connector: ADC floor, thermistor bit alone, or just under 2.5 V. Looked at every 10 s.
  for (int level : {0x00, 0x80, 0x09, 0x89}) {
    Wire.registers[0x0E] = level; Wire.reads = 0;
    for (uint32_t end = now + 10000; now < end; now += 25) detectBattery();
    assert(Wire.reads == 1 && Wire.registers[0x03] == 0x0A && Wire.registers[0x00] == 0x12);
  }

  // An I2C failure decides nothing and is retried.
  Wire.registers[0x0E] = 0x5F; Wire.broken = true;
  for (uint32_t end = now + 10000; now < end; now += 25) detectBattery();
  assert(Wire.registers[0x03] == 0x0A);
  Wire.broken = false;

  // Battery at 2.5 V or more: charging back on with the power-on limits, then no more traffic.
  Wire.registers[0x0E] = 0x0A;
  for (uint32_t end = now + 10000; now < end; now += 25) detectBattery();
  assert(Wire.registers[0x03] == 0x1A && Wire.registers[0x00] == 0x48 && Wire.registers[0x0D] == 0x13);
  Wire.reads = Wire.writes = 0; Wire.registers[0x0E] = 0x00;
  for (uint32_t end = now + 60000; now < end; now += 25) detectBattery();
  assert(Wire.reads == 0 && Wire.writes == 0);
}
"""
with tempfile.TemporaryDirectory() as directory:
    cpp = Path(directory) / "check.cpp"
    binary = Path(directory) / "check"
    cpp.write_text(check)
    subprocess.run(["c++", "-std=c++11", str(cpp), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
print("Battery: charging off on an empty connector, back on with a battery, I2C failures passed")
