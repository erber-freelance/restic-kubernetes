#!/bin/sh

set -eu

. ./init.inc.sh

echo "Starting backup at $(date +"%Y-%m-%d %H:%M:%S") (image version ${IMAGE_VERSION}))"
echo "Current dir: $(pwd)"

waitForRestoreCompleted

start=`date +%s`

runScripts pre-backup.d

# restic's stdout is kept in a file as well (tee) to read the id of the snapshot it saved. Its exit
# code travels through a file, as a pipe only reports the exit code of tee. "|| RC=$?" keeps set -e
# from aborting right here, so the error handling below is actually reached.
BACKUP_OUT_FILE=$(mktemp)
BACKUP_RC_FILE=$(mktemp)
{
    RC=0
    nice -n ${NICE_ADJUST} ionice -c ${IONICE_CLASS} -n ${IONICE_PRIO} \
        restic backup ${BACKUP_SOURCE} \
        --host ${RESTIC_HOST} \
        --exclude ${RESTORE_IN_PROGRESS_MARKER_FILENAME} \
        ${RESTIC_BACKUP_OPTIONS} || RC=$?
    echo ${RC} > ${BACKUP_RC_FILE}
} | tee ${BACKUP_OUT_FILE}
BACKUP_RESULT=$(cat "${BACKUP_RC_FILE}") || BACKUP_RESULT=
SNAPSHOT_ID=$(sed -n 's/^snapshot \([0-9a-f]\{8,\}\) saved$/\1/p' "${BACKUP_OUT_FILE}" | tail -n 1)
rm -f "${BACKUP_OUT_FILE}" "${BACKUP_RC_FILE}"

# no exit code of restic (empty or unreadable file) means we do not know whether the backup worked:
# never carry on as if it had
case "${BACKUP_RESULT}" in
    ''|*[!0-9]*)
        echo "ERROR: could not determine the exit code of restic backup (got '${BACKUP_RESULT}'), treating the backup as failed" >&2
        exit 1
        ;;
esac

# restic exit code 3: the snapshot was created, but some source files could not be read. Better
# than no backup, so the following steps (forget, marker, post-backup.d) still run. The snapshot
# gets the tag "incomplete", which the metrics exporter reports (label snapshot_tags) so that
# monitoring can alert on it.
TAGGING_FAILED=0
if [ "${BACKUP_RESULT}" = "${RESTIC_EXIT_INCOMPLETE}" ]; then
    echo "WARNING: backup incomplete (restic exit ${BACKUP_RESULT}), some files could not be read" >&2
    if [ -z "${SNAPSHOT_ID}" ]; then
        # e.g. RESTIC_BACKUP_OPTIONS contains --quiet, which suppresses the "snapshot ... saved" line
        echo "ERROR: could not determine the id of the incomplete snapshot (no 'snapshot ... saved' line in the restic output), it is NOT tagged '${RESTIC_INCOMPLETE_TAG}'" >&2
        TAGGING_FAILED=1
    else
        TAG_RESULT=0
        restic tag --retry-lock 2m --add ${RESTIC_INCOMPLETE_TAG} ${SNAPSHOT_ID} || TAG_RESULT=$?
        if [ "${TAG_RESULT}" != 0 ]; then
            echo "ERROR: tagging snapshot ${SNAPSHOT_ID} as '${RESTIC_INCOMPLETE_TAG}' failed with status ${TAG_RESULT}, the incomplete backup is invisible to monitoring" >&2
            TAGGING_FAILED=1
        fi
    fi
elif [ "${BACKUP_RESULT}" != 0 ]; then
    echo "Backup failed with status ${BACKUP_RESULT}"
    exit ${BACKUP_RESULT}
fi

if [ -n "${RESTIC_FORGET_ARGS}" ]; then
    FORGET_RESULT=0
    nice -n ${NICE_ADJUST} ionice -c ${IONICE_CLASS} -n ${IONICE_PRIO} \
        restic forget ${RESTIC_FORGET_ARGS} --host ${RESTIC_HOST} || FORGET_RESULT=$?
    if [ "${FORGET_RESULT}" != 0 ]; then
        echo "Snapshot pruning failed with status ${FORGET_RESULT}"
        exit $FORGET_RESULT
    fi
fi

# a volume that has been backed up counts as restored; only create the
# marker, never rewrite it, so a non-root sidecar needs no write access to a
# marker another user has written
[ -f "${RESTORED_MARKER_FILE}" ] || markRestored

end=`date +%s`
echo "Finished backup at $(date +"%Y-%m-%d %H:%M:%S") after $((end-start)) seconds"

runScripts post-backup.d

# only now, so that forget, marker and post-backup.d ran in any case
if [ "${TAGGING_FAILED}" != 0 ]; then
    exit 1
fi