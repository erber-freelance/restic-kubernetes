
export RESTIC_HOST=${RESTIC_HOST:-localhost}

RESTORED_MARKER_FILE=${RESTIC_DATA_DIR}${RESTIC_MARKER_FILE_SUBDIR}restic-restored.txt
RESTORE_IN_PROGRESS_MARKER_FILENAME=restic-restore-inprogress.txt
RESTORE_IN_PROGRESS_MARKER_FILE=${RESTIC_DATA_DIR}${RESTIC_MARKER_FILE_SUBDIR}${RESTORE_IN_PROGRESS_MARKER_FILENAME}

RESTORED_TXT="
  The presents of this file shows, that this volume was initialy restored.
  Removing this file leads to a full restore on the next container start."

RESTORE_IN_PROGRESS_TXT="
  The presents of this file shows, that the restore process is currently running.
  Remove this file only if something went wrong during restore."


# restic exit code "repository does not exist" (restic >= 0.17; 11 = lock failed, 12 = wrong password)
RESTIC_EXIT_REPO_NOT_FOUND=10

# restic exit code of a backup that created a snapshot but could not read some source files
RESTIC_EXIT_INCOMPLETE=3
# tag restic-exporter reports in the label snapshot_tags
RESTIC_INCOMPLETE_TAG=incomplete

# Probes the repository with `restic snapshots` (all hosts) and sets:
#   REPO_STATUS    exit code of restic (0 = repository readable, 10 = does not exist, anything else = error)
#   REPO_SNAPSHOTS stdout of restic (JSON list of all snapshots in the repository)
# The restic error message is kept in REPO_ERROR_FILE (caller prints it via printRepoError).
# Not being able to tell "repository does not exist" from "repository not reachable/locked/wrong
# password" must never lead to the assumption of a fresh start.
REPO_ERROR_FILE=/tmp/restic-repo-check.err
checkRepo() {
  REPO_SNAPSHOTS=$(restic snapshots --json --host "" 2> ${REPO_ERROR_FILE})
  REPO_STATUS=$?
}

printRepoError() {
  if [ -s ${REPO_ERROR_FILE} ]; then
    cat ${REPO_ERROR_FILE} >&2
  fi
}

markRestored() {
  echo "${RESTORED_TXT}" > ${RESTORED_MARKER_FILE}
}

markRestoreInProgress() {
  echo "${RESTORE_IN_PROGRESS_TXT}" > ${RESTORE_IN_PROGRESS_MARKER_FILE}
}

unmarkRestoreInProgress() {
  if [ -f ${RESTORE_IN_PROGRESS_MARKER_FILE} ]; then
    rm ${RESTORE_IN_PROGRESS_MARKER_FILE}
  fi
}

waitForRestoreCompletedAndExit() {
  if [ -f ${RESTORE_IN_PROGRESS_MARKER_FILE} ]; then
    echo "Restore already in progress."
    while [ -f ${RESTORE_IN_PROGRESS_MARKER_FILE} ]; do
      echo "Waiting for completion ..."
      sleep 5
    done
    # the other restore removes the in-progress marker also when it fails -> only a restored marker means success
    if [ ! -f ${RESTORED_MARKER_FILE} ]; then
      echo "The other restore did not complete successfully ('${RESTORED_MARKER_FILE}' is missing). Exit now." >&2
      exit 1
    fi
    echo "Restore completed. Exit now."
    exit 0
  fi
}

waitForRestoreCompleted() {
  if [ -f ${RESTORE_IN_PROGRESS_MARKER_FILE} ]; then
    echo "Restore already in progress."
    while [ -f ${RESTORE_IN_PROGRESS_MARKER_FILE} ]; do
      echo "Waiting for completion ..."
      sleep 5
    done
    echo "Restore completed."
  fi
}

runScripts() {
  SUB_DIR=${1}
  if [ -z "${SUB_DIR}" ]; then
    echo "No sub directory given. Exiting."
    exit 1
  fi

  # Define the directory containing the scripts
  DIR="${RESTIC_SCRIPTS_DIR}/${SUB_DIR}"


  # Check if the directory exists
  if [ -d "${DIR}" ]; then
      echo "Running scripts from ${DIR}"

      # Change to the directory
      cd "${DIR}"

      # Loop over each script in the directory (the glob stays literal when the
      # directory is empty, so guard with a file test)
      for FILE in *.sh
      do
          [ -f ${FILE} ] || continue
          echo "Running ${FILE}"
          if ! sh ./"${FILE}"; then
            echo "Script ${DIR}/${FILE} failed." >&2
            return 1
          fi
      done
  fi

}
