# Zammad EntraSync

Zammad package that assigns roles based on Microsoft Entra ID security groups.

**Status: in development, not released yet.**

## Features

- One Entra security group for full access (RW) and one for read access (RO) per Zammad group. Members become agents.
- Optional group for administrators.
- Overview of the current access compared with Entra, with CSV export.
- Shows all changes before they are applied, manually once or automatically at an interval.
- Every changed mapping needs a manual check first. Mass revocations stop the automatic synchronization.
- Log of all changes.
- Read-only access to Entra (`GroupMember.Read.All`), sign-in with a certificate.
- Accounts without a Microsoft link, such as a local emergency administrator, are never changed.

Setup guide: https://wiki.skit.center/books/zammad-entrasync-pub/page/setup-guide

## Build

    ruby bin/build    # creates build/skit_entra_sync-<version>.zpm

## Tests

Logic, Zammad is not required (Ruby 3.4 with the gems minitest and jwt):

    ruby -e 'Dir["./test/*_test.rb"].each { |f| require f }'

Integration, inside a disposable Zammad 7.3 with the package installed. The database name must end with `_dev` or `_test`:

    rails runner test/integration/sync_test.rb

## License

AGPL-3.0, see [LICENSE](LICENSE).
