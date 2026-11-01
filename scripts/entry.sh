#!/bin/sh

. ./init.inc.sh

backup_on_exit() {
  echo "Shutdown... backup on exit"
  ./backup.sh
}

# no automatic backups at all (also not on exit) when continuous backup is disabled
if [ "${RESTIC_BACKUP_ON_EXIT}" = "1" ] && [ "${RESTIC_CONT_BACKUP}" = "1" ]; then
  trap backup_on_exit SIGTERM
fi

echo "Starting... image version ${IMAGE_VERSION}"

export RESTIC_HOST=${RESTIC_HOST:-localhost}

# Restore already happened (marker file on the volume): nothing to do and no need to touch the
# repository, so a temporarily unreachable storage does not keep an already restored system from starting.
if [ "${RESTIC_RESTORE}" = "1" ] && [ -f ${RESTORED_MARKER_FILE} ]; then
  echo "Restore is requested and the file '${RESTORED_MARKER_FILE}' is present -> skip restore."
  exit 0
fi

# Without continuous backup this container only reads from the repository (e.g. a test system
# restored from prod, possibly sharing the prod repository): never unlock, init or check it
# automatically, as that would modify/interfere with the repository.
if [ "${RESTIC_CONT_BACKUP}" = "1" ]; then
  echo "unlock at startup"
  restic unlock || echo "restic unlock failed with status $? (continuing, the repository check below decides)" >&2
else
  echo "Continuous backup is disabled -> skip unlock at startup"
fi

# Only restic exit code 10 means "repository does not exist". Any other failure (storage not
# reachable, wrong credentials/password, repository locked, ...) must NOT be mistaken for it:
# a fresh start on an empty volume would be backed up over the good snapshots.
echo "check for existence/sanity of repo '${RESTIC_REPOSITORY}'"
checkRepo
echo "repo check status: ${REPO_STATUS}"

if [ ${REPO_STATUS} != 0 ] && [ ${REPO_STATUS} != ${RESTIC_EXIT_REPO_NOT_FOUND} ]; then
  echo "ERROR: the repository '${RESTIC_REPOSITORY}' could not be accessed (restic exit status ${REPO_STATUS}); it is NOT treated as missing -> abort (no restore skip, no init)." >&2
  printRepoError
  exit ${REPO_STATUS}
fi

if [ ${REPO_STATUS} = ${RESTIC_EXIT_REPO_NOT_FOUND} ]; then
  if [ "${RESTIC_RESTORE}" = "1" ]; then
    echo "Restore is requested but the repository '${RESTIC_REPOSITORY}' does not exist, assuming starting from scratch -> skip restore."
    markRestored
    exit 0
  fi

  # initialize the repo only if it does not exist
  if [ "${RESTIC_CONT_BACKUP}" != "1" ]; then
    echo "Repository '${RESTIC_REPOSITORY}' does not exist, continuous backup is disabled -> skip init."
  else
    echo "Initializing restic repository at '${RESTIC_REPOSITORY}'..."
    restic init
    init_status=$?

    if [ $init_status != 0 ]; then
      echo "Failed to initialize restic repository (restic exit status ${init_status})." >&2
      exit 1
    fi
  fi
elif [ "${RESTIC_RESTORE}" = "1" ] && [ "${REPO_SNAPSHOTS}" = "[]" ]; then
  # repository exists and is readable, but nothing was ever backed up (e.g. initialized by the sidecar before its first backup)
  echo "Restore is requested but the repository '${RESTIC_REPOSITORY}' contains no snapshots, assuming starting from scratch -> skip restore."
  markRestored
  exit 0
fi

if [ "${RESTIC_RESTORE}" = "1" ]; then
  echo "Restore is requested and the file '${RESTORED_MARKER_FILE}' is not present -> going to restore."
  ./restore.sh ${RESTIC_RESTORE_SNAPSHOT} --target /
  exit $?
else
  if [ "${RESTIC_INSTANT_BACKUP}" = "1" ]; then
    echo "Instant backup is requested -> going to backup."
    ./backup.sh
  else
    echo "Configure cron and keep running."

    # supercronic instead of busybox crond: it runs as any user (crond needs
    # root), reads a plain crontab from a writable path, passes the container
    # environment to the jobs and logs their output to stdout. It stays in the
    # background so `wait` can be interrupted by SIGTERM and the backup-on-exit
    # trap still runs.
    {
      if [ "${RESTIC_CONT_BACKUP}" = "1" ]; then
        echo "Continuous backup is enabled -> scheduling backups (${BACKUP_CRON})." >&2
        echo "${BACKUP_CRON} cd / && ./backup.sh"
        echo "${CHECK_CRON} cd / && ./check.sh"
      else
        echo "Continuous backup is disabled (RESTIC_CONT_BACKUP=${RESTIC_CONT_BACKUP}) -> no scheduled backup/check, on-demand only." >&2
      fi
    } > ${CRONTAB_FILE}
    supercronic -passthrough-logs ${CRONTAB_FILE} &

    # the exporter reads the repository continuously (stats, locks, check) -> not with disabled continuous backup
    if [ "${RESTIC_CONT_BACKUP}" != "1" ]; then
      echo "Continuous backup is disabled -> not starting metrics exporter."
    elif [ "${RESTIC_EXPORTER_ENABLED}" = "1" ]; then
      echo "Starting metrics exporter..."
      ./exporter.sh &
    else
      echo "Metrics exporter is disabled (RESTIC_EXPORTER_ENABLED=${RESTIC_EXPORTER_ENABLED}) -> not starting metrics exporter."
    fi

    echo "Container setup complete."
    wait
  fi
fi
