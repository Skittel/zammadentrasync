# Zammad EntraSync

Zammad package that assigns roles based on Microsoft Entra ID security groups.

**Status: early development. There is no installable package yet.**

## Planned behaviour

- Agent and admin access are controlled by two separate security groups.
- Further groups grant functional roles with ticket group permissions, only together with agent membership.
- Leaving a group revokes the role with the next successful synchronization.
- Preview mode, protected accounts and a stop on mass revocation.

Documentation: https://wiki.skit.center/books/zammad-entrasync-pub

## Tests

Ruby 3.4 and minitest are required. Zammad is not.

    ruby -e 'Dir["./test/*_test.rb"].each { |f| require f }'

## License

AGPL-3.0, see [LICENSE](LICENSE).
