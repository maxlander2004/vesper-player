/// Whether a download should wait for Wi-Fi.
bool shouldHoldForWifi(bool wifiOnly, bool isWifi) {
  return wifiOnly && !isWifi;
}

/// Status text for a download that is waiting for Wi-Fi.
String wifiWaitingText() => 'Waiting for Wi-Fi';
