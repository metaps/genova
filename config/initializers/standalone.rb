# Without a TTY, stdout is buffered and the deployment log would not appear until the process ends.
$stdout.sync = true if ENV['GENOVA_STANDALONE'] == 'true'
