/*
  TrackCtl - Drama Sound Controller remote
  Board:   ESP32-C3 SuperMini
  Display: SSD1306 128x64 I2C OLED  (SDA = GPIO3, SCL = GPIO4)
  Buttons: PLAY = GPIO5, NEXT = GPIO6, PREVIOUS = GPIO7 (other leg of each button to GND)

  BLE protocol (plain ASCII text)
    Service  d7a40001-5b3e-4c1a-9a5e-0d4a7c1f0001
    Command  d7a40002-5b3e-4c1a-9a5e-0d4a7c1f0001  NOTIFY  ESP32 -> app  "PLAY" | "NEXT" | "PREV"
    Display  d7a40003-5b3e-4c1a-9a5e-0d4a7c1f0001  WRITE   app -> ESP32  "<P|S>|<number>|<total>|<short name>"
             P = playing, S = stopped.  Example: "S|3|7|Fight"

  Libraries: "U8g2" by oliver (install from Library Manager).
             The BLE library is built into the ESP32 board package.
*/

#include <Arduino.h>
#include <U8g2lib.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>

#define SERVICE_UUID "d7a40001-5b3e-4c1a-9a5e-0d4a7c1f0001"
#define COMMAND_UUID "d7a40002-5b3e-4c1a-9a5e-0d4a7c1f0001"
#define DISPLAY_UUID "d7a40003-5b3e-4c1a-9a5e-0d4a7c1f0001"

const int PIN_SDA = 3;
const int PIN_SCL = 4;
const int PIN_PLAY = 5;
const int PIN_NEXT = 6;
const int PIN_PREV = 7;

const unsigned long DEBOUNCE_MS = 30;   // contact must be stable this long
const unsigned long LOCKOUT_MS = 250;   // ignore the same button for this long after a press

U8G2_SSD1306_128X64_NONAME_F_HW_I2C u8g2(U8G2_R0, U8X8_PIN_NONE, PIN_SCL, PIN_SDA);

BLECharacteristic *commandChar = nullptr;

volatile bool bleConnected = false;
volatile bool hasPending = false;
char pendingBuf[48];

bool synced = false;     // have we received a state from the app yet?
bool playing = false;
int trackNum = 0;
int trackTotal = 0;
String trackName = "";
bool dirty = true;
unsigned long toastUntil = 0;

// ---------- BLE callbacks ----------

class ServerCB : public BLEServerCallbacks {
  void onConnect(BLEServer *s) override {
    bleConnected = true;
    synced = false;
    dirty = true;
  }
  void onDisconnect(BLEServer *s) override {
    bleConnected = false;
    synced = false;
    dirty = true;
    BLEDevice::getAdvertising()->start();  // allow reconnecting
  }
};

class DisplayCB : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    String v = String(c->getValue().c_str());
    strncpy(pendingBuf, v.c_str(), sizeof(pendingBuf) - 1);
    pendingBuf[sizeof(pendingBuf) - 1] = 0;
    hasPending = true;
  }
};

// Parses "P|3|7|Fight"
void applyState(const String &s) {
  int a = s.indexOf('|');
  int b = s.indexOf('|', a + 1);
  int c = s.indexOf('|', b + 1);
  if (a < 0 || b < 0 || c < 0) return;
  playing = s.substring(0, a) == "P";
  trackNum = s.substring(a + 1, b).toInt();
  trackTotal = s.substring(b + 1, c).toInt();
  trackName = s.substring(c + 1);
  synced = true;
  dirty = true;
}

// ---------- Buttons with debounce ----------

struct Btn {
  uint8_t pin;
  const char *cmd;
  bool lastRead;
  bool stable;
  unsigned long changedAt;
  unsigned long lastFire;
};

Btn btns[3] = {
  {PIN_PLAY, "PLAY", HIGH, HIGH, 0, 0},
  {PIN_NEXT, "NEXT", HIGH, HIGH, 0, 0},
  {PIN_PREV, "PREV", HIGH, HIGH, 0, 0},
};

void fire(const char *cmd) {
  if (!bleConnected || commandChar == nullptr) {
    toastUntil = millis() + 1200;  // show "NO LINK"
    dirty = true;
    return;
  }
  commandChar->setValue((uint8_t *)cmd, strlen(cmd));
  commandChar->notify();
}

void scanButtons() {
  unsigned long now = millis();
  for (int i = 0; i < 3; i++) {
    Btn &b = btns[i];
    bool r = digitalRead(b.pin);  // HIGH = released, LOW = pressed
    if (r != b.lastRead) {
      b.lastRead = r;
      b.changedAt = now;
    }
    if ((now - b.changedAt) > DEBOUNCE_MS && r != b.stable) {
      b.stable = r;
      if (r == LOW && (now - b.lastFire) > LOCKOUT_MS) {
        b.lastFire = now;
        fire(b.cmd);
      }
    }
  }
}

// ---------- OLED drawing ----------

void centerStr(const char *s, int y) {
  int w = u8g2.getStrWidth(s);
  u8g2.drawStr((128 - w) / 2, y, s);
}

void draw() {
  u8g2.clearBuffer();

  // Header line
  u8g2.setFont(u8g2_font_6x10_tr);
  u8g2.drawStr(0, 9, bleConnected ? "BT:OK" : "BT:--");
  const char *st = "";
  if (millis() < toastUntil) st = "NO LINK";
  else if (!bleConnected) st = "";
  else if (!synced) st = "SYNC...";
  else st = playing ? "PLAYING" : "STOPPED";
  u8g2.drawStr(128 - u8g2.getStrWidth(st), 9, st);
  u8g2.drawHLine(0, 12, 128);

  if (!bleConnected) {
    u8g2.setFont(u8g2_font_helvB14_tr);
    centerStr("TrackCtl", 38);
    u8g2.setFont(u8g2_font_6x10_tr);
    centerStr("Waiting for app...", 56);
  } else if (!synced) {
    u8g2.setFont(u8g2_font_helvB14_tr);
    centerStr("Connected", 40);
  } else if (trackTotal == 0) {
    u8g2.setFont(u8g2_font_helvB14_tr);
    centerStr("No tracks", 40);
  } else {
    // Big track number + "/total"
    char num[8];
    snprintf(num, sizeof(num), "%d", trackNum);
    u8g2.setFont(u8g2_font_logisoso24_tr);
    int nw = u8g2.getStrWidth(num);
    u8g2.drawStr(0, 44, num);
    char tot[10];
    snprintf(tot, sizeof(tot), "/%d", trackTotal);
    u8g2.setFont(u8g2_font_6x10_tr);
    u8g2.drawStr(nw + 3, 44, tot);

    // Short name along the bottom
    u8g2.setFont(u8g2_font_helvB14_tr);
    if (u8g2.getStrWidth(trackName.c_str()) > 126) u8g2.setFont(u8g2_font_helvB10_tr);
    centerStr(trackName.c_str(), 63);
  }
  u8g2.sendBuffer();
}

// ---------- setup / loop ----------

void setup() {
  Serial.begin(115200);
  pinMode(PIN_PLAY, INPUT_PULLUP);
  pinMode(PIN_NEXT, INPUT_PULLUP);
  pinMode(PIN_PREV, INPUT_PULLUP);

  u8g2.begin();
  draw();

  BLEDevice::init("TrackCtl");
  BLEServer *server = BLEDevice::createServer();
  server->setCallbacks(new ServerCB());

  BLEService *service = server->createService(SERVICE_UUID);

  commandChar = service->createCharacteristic(
    COMMAND_UUID, BLECharacteristic::PROPERTY_NOTIFY | BLECharacteristic::PROPERTY_READ);
  commandChar->addDescriptor(new BLE2902());

  BLECharacteristic *displayChar = service->createCharacteristic(
    DISPLAY_UUID, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
  displayChar->setCallbacks(new DisplayCB());

  service->start();

  BLEAdvertising *adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SERVICE_UUID);
  adv->setScanResponse(true);
  BLEDevice::startAdvertising();
}

void loop() {
  scanButtons();

  if (hasPending) {
    String s = String(pendingBuf);
    hasPending = false;
    applyState(s);
  }

  static unsigned long lastToast = 0;
  if (toastUntil != 0 && millis() >= toastUntil && lastToast != toastUntil) {
    lastToast = toastUntil;
    dirty = true;
  }

  if (dirty) {
    dirty = false;
    draw();
  }
  delay(2);
}
