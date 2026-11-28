#!/bin/sh

. ./init.inc.sh

start=`date +%s`

echo "Check if restore is already in progress"

waitForRestoreCompletedAndExit

markRestoreInProgress

# a failed restore must never end with the "restored" marker (and exit 0): the application would
# start on an empty/incomplete volume and the marker would prevent every further restore attempt
if ! runScripts pre-restore.d; then
  echo "A pre-restore script failed -> restore aborted, no restored marker written." >&2
  unmarkRestoreInProgress
  exit 1
fi

echo "Starting restore at $(date +"%Y-%m-%d %H:%M:%S") (image version ${IMAGE_VERSION}))"
RESTORE_RESULT=0
restic restore --host ${RESTIC_HOST} ${RESTIC_RESTORE_OPTIONS} ${@} || RESTORE_RESULT=$?

if [ $RESTORE_RESULT != 0 ]; then
  echo "Restore failed with status ${RESTORE_RESULT} -> no restored marker written." >&2
  unmarkRestoreInProgress
  exit $RESTORE_RESULT
fi

markRestored

unmarkRestoreInProgress

end=`date +%s`
echo "Finished restore at $(date +"%Y-%m-%d %H:%M:%S") after $((end-start)) seconds"

runScripts post-restore.d