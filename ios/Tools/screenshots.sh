#!/bin/zsh
# Takes the screenshots for the pictures of the README from the demo screens. Run from ios/ with a booted iPhone 17 Pro that has a debug build:
#   Tools/screenshots.sh <simulator id> <bundle id> <folder> && swift Tools/make-pictures.swift <folder> ../docs/images
set -e
[[ $# == 3 ]] || { echo "screenshots.sh <simulator id> <bundle id> <folder>"; exit 1 }
simulator=$1 app=$2 folder=$3
mkdir -p $folder
xcrun simctl ui $simulator appearance light
xcrun simctl ui $simulator content_size large
xcrun simctl status_bar $simulator override --time 9:41 --batteryState discharging --batteryLevel 100 --cellularMode active --cellularBars 4 --wifiMode active --wifiBars 3 --operatorName ""

take() {
  local name=$1 screen=$2; shift 2
  # The app gets a time zone in which it is 9:41 now, so that the times of the messages fit the clock.
  local minutes=$(( 581 - 10#$(date -u +%H) * 60 - 10#$(date -u +%M) )) sign=+
  (( minutes < -720 )) && (( minutes += 1440 ))
  (( minutes < 0 )) && { sign=-; (( minutes = -minutes )) }
  SIMCTL_CHILD_TZ=$(printf "GMT%s%02d%02d" $sign $((minutes / 60)) $((minutes % 60))) \
    xcrun simctl launch --terminate-running-process $simulator $app -demo $screen -AppleLanguages "(en)" -AppleLocale en_US "$@" > /dev/null
  sleep 6
  xcrun simctl io $simulator screenshot --type=png $folder/$name.png 2> /dev/null
  echo $name
}

take chats chats
take call call
take live call-live
take chat thread
take new-chat new-chat-typed
take settings settings -voice.id mac:en-phonon-harper
take question high
xcrun simctl status_bar $simulator clear
