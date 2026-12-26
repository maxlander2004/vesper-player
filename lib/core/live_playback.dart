/// Rules for live TV items. Live channels have no duration, no resume point,
/// no autoplay-next and no skip-intro.
bool isLiveItem({required bool itemIsLive, bool episodeIsLive = false}) =>
    itemIsLive || episodeIsLive;

bool shouldSaveProgress(bool isLive) => !isLive;

bool shouldAutoplayNext(bool isLive) => !isLive;

bool showSeekBar(bool isLive) => !isLive;

bool showDuration(bool isLive) => !isLive;

/// Whether seeking is allowed on this item. Live channels cannot seek.
bool canSeek(bool isLive) => !isLive;

bool allowSeek(bool isLive) => !isLive;

bool isSeekAllowed(bool isLive) => !isLive;

/// Whether [message] is a seek-related error from the player.
bool isSeekError(String message) {
  final lower = message.toLowerCase();
  return lower.contains('seek') ||
      lower.contains('not seekable') ||
      lower.contains('cannot seek') ||
      lower.contains('can\'t seek') ||
      lower.contains('seeking is not possible') ||
      lower.contains('seek failed') ||
      lower.contains('operation not permitted') && lower.contains('seek');
}

bool isLiveSeekError(String message) => isSeekError(message);

bool isSeekErrorMessage(String message) => isSeekError(message);

bool isLiveSeekErrorMessage(String message) => isSeekError(message);

bool isSeekFailure(String message) => isSeekError(message);

/// Short note shown when the user tries to seek on a live channel.
const String liveCannotSeekMessage = 'Live channel, cannot seek';
