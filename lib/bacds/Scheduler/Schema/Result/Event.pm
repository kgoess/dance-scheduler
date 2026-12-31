use utf8;
package bacds::Scheduler::Schema::Result::Event;

# Created by DBIx::Class::Schema::Loader
# DO NOT MODIFY THE FIRST PART OF THIS FILE

=head1 NAME

bacds::Scheduler::Schema::Result::Event

=cut

use strict;
use warnings;

use base 'DBIx::Class::Core';

=head1 COMPONENTS LOADED

=over 4

=item * L<DBIx::Class::InflateColumn::DateTime>

=back

=cut

__PACKAGE__->load_components("InflateColumn::DateTime");

=head1 TABLE: C<events>

=cut

__PACKAGE__->table("events");

=head1 ACCESSORS

=head2 event_id

  data_type: 'integer'
  is_auto_increment: 1
  is_nullable: 0

=head2 name

  data_type: 'varchar'
  is_nullable: 1
  size: 255

=head2 synthetic_name

  data_type: 'varchar'
  is_nullable: 1
  size: 255

=head2 start_date

  data_type: 'date'
  datetime_undef_if_invalid: 1
  is_nullable: 0

=head2 start_time

  data_type: 'time'
  is_nullable: 1

=head2 end_date

  data_type: 'date'
  datetime_undef_if_invalid: 1
  is_nullable: 1

=head2 end_time

  data_type: 'time'
  is_nullable: 1

=head2 short_desc

  data_type: 'varchar'
  is_nullable: 1
  size: 2048

=head2 custom_url

  data_type: 'varchar'
  is_nullable: 1
  size: 255

=head2 custom_pricing

  data_type: 'longtext'
  is_nullable: 1

=head2 is_series_defaults

  data_type: 'tinyint'
  is_nullable: 1

=head2 series_id

  data_type: 'integer'
  is_foreign_key: 1
  is_nullable: 1

=head2 is_canceled

  data_type: 'tinyint'
  default_value: 0
  is_nullable: 0

=head2 is_deleted

  data_type: 'tinyint'
  default_value: 0
  is_nullable: 0

=head2 created_ts

  data_type: 'datetime'
  datetime_undef_if_invalid: 1
  is_nullable: 0

=head2 modified_ts

  data_type: 'timestamp'
  datetime_undef_if_invalid: 1
  default_value: 'current_timestamp()'
  is_nullable: 0

=head2 long_desc

  data_type: 'longtext'
  is_nullable: 1

=head2 and_friends

  data_type: 'tinyint'
  default_value: 0
  is_nullable: 0

=head2 photo_url

  data_type: 'varchar'
  is_nullable: 1
  size: 255

=head2 uuid

  data_type: 'char'
  default_value: 'uuid()'
  is_nullable: 0
  size: 36

=head2 force_canon_ical

  data_type: 'tinyint'
  default_value: 0
  is_nullable: 0

=cut

__PACKAGE__->add_columns(
  "event_id",
  { data_type => "integer", is_auto_increment => 1, is_nullable => 0 },
  "name",
  { data_type => "varchar", is_nullable => 1, size => 255 },
  "synthetic_name",
  { data_type => "varchar", is_nullable => 1, size => 255 },
  "start_date",
  { data_type => "date", datetime_undef_if_invalid => 1, is_nullable => 0 },
  "start_time",
  { data_type => "time", is_nullable => 1 },
  "end_date",
  { data_type => "date", datetime_undef_if_invalid => 1, is_nullable => 1 },
  "end_time",
  { data_type => "time", is_nullable => 1 },
  "short_desc",
  { data_type => "varchar", is_nullable => 1, size => 2048 },
  "custom_url",
  { data_type => "varchar", is_nullable => 1, size => 255 },
  "custom_pricing",
  { data_type => "longtext", is_nullable => 1 },
  "is_series_defaults",
  { data_type => "tinyint", is_nullable => 1 },
  "series_id",
  { data_type => "integer", is_foreign_key => 1, is_nullable => 1 },
  "is_canceled",
  { data_type => "tinyint", default_value => 0, is_nullable => 0 },
  "is_deleted",
  { data_type => "tinyint", default_value => 0, is_nullable => 0 },
  "created_ts",
  {
    data_type => "datetime",
    datetime_undef_if_invalid => 1,
    is_nullable => 0,
  },
  "modified_ts",
  {
    data_type => "timestamp",
    datetime_undef_if_invalid => 1,
    default_value => "current_timestamp()",
    is_nullable => 0,
  },
  "long_desc",
  { data_type => "longtext", is_nullable => 1 },
  "and_friends",
  { data_type => "tinyint", default_value => 0, is_nullable => 0 },
  "photo_url",
  { data_type => "varchar", is_nullable => 1, size => 255 },
  "uuid",
  {
    data_type => "char",
    default_value => "uuid()",
    is_nullable => 0,
    size => 36,
  },
  "force_canon_ical",
  { data_type => "tinyint", default_value => 0, is_nullable => 0 },
);

=head1 PRIMARY KEY

=over 4

=item * L</event_id>

=back

=cut

__PACKAGE__->set_primary_key("event_id");

=head1 UNIQUE CONSTRAINTS

=head2 C<events_uuid_unique>

=over 4

=item * L</uuid>

=back

=cut

__PACKAGE__->add_unique_constraint("events_uuid_unique", ["uuid"]);

=head1 RELATIONS

=head2 event_band_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::EventBandMap>

=cut

__PACKAGE__->has_many(
  "event_band_maps",
  "bacds::Scheduler::Schema::Result::EventBandMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 event_callers_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::EventCallersMap>

=cut

__PACKAGE__->has_many(
  "event_callers_maps",
  "bacds::Scheduler::Schema::Result::EventCallersMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 event_parent_orgs_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::EventParentOrgsMap>

=cut

__PACKAGE__->has_many(
  "event_parent_orgs_maps",
  "bacds::Scheduler::Schema::Result::EventParentOrgsMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 event_role_pairs_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::EventRolePairsMap>

=cut

__PACKAGE__->has_many(
  "event_role_pairs_maps",
  "bacds::Scheduler::Schema::Result::EventRolePairsMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 event_styles_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::EventStylesMap>

=cut

__PACKAGE__->has_many(
  "event_styles_maps",
  "bacds::Scheduler::Schema::Result::EventStylesMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 event_talent_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::EventTalentMap>

=cut

__PACKAGE__->has_many(
  "event_talent_maps",
  "bacds::Scheduler::Schema::Result::EventTalentMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 event_team_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::EventTeamMap>

=cut

__PACKAGE__->has_many(
  "event_team_maps",
  "bacds::Scheduler::Schema::Result::EventTeamMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 event_venues_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::EventVenuesMap>

=cut

__PACKAGE__->has_many(
  "event_venues_maps",
  "bacds::Scheduler::Schema::Result::EventVenuesMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 programmer_events_maps

Type: has_many

Related object: L<bacds::Scheduler::Schema::Result::ProgrammerEventsMap>

=cut

__PACKAGE__->has_many(
  "programmer_events_maps",
  "bacds::Scheduler::Schema::Result::ProgrammerEventsMap",
  { "foreign.event_id" => "self.event_id" },
  { cascade_copy => 0, cascade_delete => 0 },
);

=head2 series

Type: belongs_to

Related object: L<bacds::Scheduler::Schema::Result::Series>

=cut

__PACKAGE__->belongs_to(
  "series",
  "bacds::Scheduler::Schema::Result::Series",
  { series_id => "series_id" },
  {
    is_deferrable => 1,
    join_type     => "LEFT",
    on_delete     => "RESTRICT",
    on_update     => "RESTRICT",
  },
);


# Created by DBIx::Class::Schema::Loader v0.07052 @ 2026-10-01 12:50:18
# DO NOT MODIFY THIS OR ANYTHING ABOVE! md5sum:m5PRB6J3kXUUOzWjbcLurA

__PACKAGE__->many_to_many(bands => 'event_band_maps', 'band');
__PACKAGE__->many_to_many(teams => 'event_team_maps', 'team');
__PACKAGE__->many_to_many(callers => 'event_callers_maps', 'caller');
__PACKAGE__->many_to_many(parent_orgs => 'event_parent_orgs_maps', 'parent_org');
__PACKAGE__->many_to_many(styles => 'event_styles_maps', 'style');
__PACKAGE__->many_to_many(role_pairs => 'event_role_pairs_maps', 'role_pair');
__PACKAGE__->many_to_many(talent => 'event_talent_maps', 'talent');
__PACKAGE__->many_to_many(venues => 'event_venues_maps', 'venue');


use Role::Tiny::With;
with 'bacds::Scheduler::Schema::Role::AutoTimestamps';
with 'bacds::Scheduler::Schema::Role::EventCalendarLinks';

=head2 ordered_bands, ordered_callers, ordered_parent_orgs, ordered_role_pairs, ordered_styles, ordered_talent, ordered_teams, ordered_venues

Each returns the related rows sorted by the mapping table's C<ordering>,
like

    $event->bands({}, { order_by => 'me.ordering' })

but that runs a new query for every event. These sort the mapping rows in
perl instead, so when the event came from a resultset that prefetched the
mapping table and the other end (e.g. search_events in
bacds::Scheduler::Model::DanceFinder), they use the prefetched rows and
don't query at all. Without a prefetch they still work, just with queries.

They return a list, or an arrayref in scalar context.

=cut

foreach my $rel (
    [ordered_bands       => event_band_maps        => 'band'      ],
    [ordered_callers     => event_callers_maps     => 'caller'    ],
    [ordered_parent_orgs => event_parent_orgs_maps => 'parent_org'],
    [ordered_role_pairs  => event_role_pairs_maps  => 'role_pair' ],
    [ordered_styles      => event_styles_maps      => 'style'     ],
    [ordered_talent      => event_talent_maps      => 'talent'    ],
    [ordered_teams       => event_team_maps        => 'team'      ],
    [ordered_venues      => event_venues_maps      => 'venue'     ],
) {
    my ($method, $map_rel, $other) = @$rel;
    no strict 'refs';
    *{__PACKAGE__ . "::$method"} = sub {
        my ($self) = @_;
        # list context, so a prefetched relationship comes from its cache
        my @maps = $self->$map_rel;
        my @rows = map { $_->$other }
            sort { ($a->ordering // 0) <=> ($b->ordering // 0) } @maps;
        return wantarray ? @rows : \@rows;
    };
}

=head2 lineup

The event's bands and talent, arranged for the public listings. Returns

    {
        bands   => [ { band => $band, members => [ $talent, ... ] }, ... ],
        others  => [ $talent, ... ],
        grouped => 1, # or 0
    }

When there are several bands, each one's C<members> are the talent booked for
this event who belong to that band (someone who's in two of the bands is
listed in both), and C<others> are the talent who aren't in any of them.
Regular members who aren't booked for this event aren't included.

With one band or none, or if none of the talent belongs to any of the bands,
there's nothing to sort out, so C<grouped> is 0, every C<members> is empty,
and all the talent is in C<others>.

Makes no queries if the event came from search_events in
bacds::Scheduler::Model::DanceFinder, see above.

=cut

sub lineup {
    my ($self) = @_;

    my @bands  = map +{ band => $_, members => [] }, $self->ordered_bands;
    my @talent = $self->ordered_talent;

    my %is_grouped; # by talent_id
    if (@bands > 1) {
        foreach my $entry (@bands) {
            my %in_band = map { $_->talent_id => 1 } $entry->{band}->band_memberships;
            my @members = grep $in_band{$_->talent_id}, @talent;
            $entry->{members} = \@members;
            $is_grouped{$_->talent_id} = 1 for @members;
        }
    }

    return {
        bands   => \@bands,
        others  => [ grep !$is_grouped{$_->talent_id}, @talent ],
        grouped => %is_grouped ? 1 : 0,
    };
}

sub get_fields_for_programmer_row {
    my ($self) = @_;
    return {
        id => $self->event_id,
        name => $self->synthetic_name,
    };
}
1;
