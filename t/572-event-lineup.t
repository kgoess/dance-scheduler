# Tests for Event->lineup, and how the public listings and the weekly email
# show which talent is playing with which band

use 5.32.1;
use warnings;

use Data::UUID;
use Template;
use Test::More;

use bacds::Scheduler::Model::DanceFinder;
use bacds::Scheduler::Util::Db qw/get_dbh/;
use bacds::Scheduler::Util::Escape;
use bacds::Scheduler::Util::Test qw/setup_test_db get_tester/;
use bacds::Scheduler::Util::Time qw/get_now/;

$ENV{TEST_NOW} = 1651112285; # 2022-04-27 19:18:05

setup_test_db;
my $dbh = get_dbh();

# counts the SQL statements run while it's installed
package QueryCounter {
    our $count = 0;
    sub new { bless {}, shift }
    sub query_start { $count++ }
    sub query_end {}
    sub AUTOLOAD {}
}

my $uuid_gen = Data::UUID->new;
my $contra = $dbh->resultset('Style')->create({ name => 'CONTRA' });

my %talent = map {
    $_ => $dbh->resultset('Talent')->create({ name => $_ })
} qw/Ann Bob Cat Dee Eve Sub/;
$talent{Ann}->update({ url => 'https://ann.example/' });

my %band;
sub make_band {
    my ($name, @members) = @_;
    $band{$name} = $dbh->resultset('Band')->create({ name => $name });
    my $i = 1;
    $band{$name}->add_to_talents($talent{$_}, { ordering => $i++ }) for @members;
}
make_band('Beavers', qw/Ann Bob Cat/);
make_band('Dinner',  qw/Dee Eve Ann/);
make_band('Unknowns'); # nobody entered the members

my $caller = $dbh->resultset('Caller')->create({ name => 'Cal' });

# each is [ description, bands, talent, expected listing, other event args ]
my @cases = (
    [ 'several bands, members in the event order, absent members left out',
      [qw/Beavers Dinner/], [qw/Bob Eve Dee/],
      'Cal calling with Beavers (Bob), Dinner (Eve, Dee)' ],
    [ 'talent in none of the bands goes at the end',
      [qw/Beavers Dinner/], [qw/Sub Bob Dee/],
      'Cal calling with Beavers (Bob), Dinner (Dee), plus Sub' ],
    [ 'someone in two of the bands is in both',
      [qw/Beavers Dinner/], [qw/Ann Bob/],
      'Cal calling with Beavers (Ann, Bob), Dinner (Ann)' ],
    [ 'a band with none of its members booked has no parentheses',
      [qw/Dinner Beavers/], [qw/Bob/],
      'Cal calling with Dinner, Beavers (Bob)' ],
    [ 'none of the talent is in any of the bands',
      [qw/Unknowns Beavers/], [qw/Sub Dee/],
      'Cal calling with Unknowns, Beavers: Sub, Dee' ],
    [ 'several bands, no talent',
      [qw/Beavers Dinner/], [],
      'Cal calling with Beavers, Dinner' ],
    [ 'one band is not grouped, even with a sub',
      [qw/Beavers/], [qw/Bob Sub Cat/],
      'Cal calling with Beavers: Bob, Sub, Cat' ],
    [ 'one band, no talent', [qw/Beavers/], [], 'Cal calling with Beavers' ],
    [ 'talent, no band', [], [qw/Ann Bob/], 'Cal calling with Ann, Bob' ],
    [ 'no music', [], [], 'Cal calling' ],
    [ 'no caller', [qw/Beavers Dinner/], [qw/Bob Dee/],
      'Music by Beavers (Bob), Dinner (Dee)', no_caller => 1 ],
);

# one event a day, starting tomorrow, so they're listed in this order. The
# short_desc marks where each one's lineup ends.
my $n = 0;
foreach my $case (@cases) {
    my (undef, $bands, $talent, undef, %opt) = @$case;
    $n++;
    my $event = $dbh->resultset('Event')->create({
        synthetic_name => "event $n",
        short_desc     => "[end $n]",
        start_date     => get_now()->add(days => $n)->ymd,
        uuid           => $uuid_gen->to_string($uuid_gen->create),
    });
    $event->add_to_styles($contra, { ordering => 1 });
    $event->add_to_callers($caller, { ordering => 1 }) unless $opt{no_caller};
    my $i = 1;
    $event->add_to_bands($band{$_}, { ordering => $i++ }) for @$bands;
    $i = 1;
    $event->add_to_talent($talent{$_}, { ordering => $i++ }) for @$talent;
}

#
# the method
#
my @events = bacds::Scheduler::Model::DanceFinder->search_events->all;
is scalar(@events), scalar(@cases), 'found all the events';

$dbh->storage->debugobj(QueryCounter->new);
$dbh->storage->debug(1);
my @lineups = map $_->lineup, @events;
$dbh->storage->debug(0);
is $QueryCounter::count, 0, 'lineup makes no queries on events from search_events';

sub names { [ map $_->name, @{ $_[0] } ] }
is_deeply [ map +{ band => $_->{band}->name, members => names($_->{members}) },
            @{ $lineups[1]{bands} } ],
          [ { band => 'Beavers', members => ['Bob'] },
            { band => 'Dinner',  members => ['Dee'] } ],
          'bands with their members';
is_deeply names($lineups[1]{others}), ['Sub'], 'others';
is $lineups[1]{grouped}, 1, 'grouped with several bands';
is $lineups[6]{grouped}, 0, 'not grouped with one band';
is_deeply names($lineups[6]{others}), [qw/Bob Sub Cat/], 'one band: all the talent is in others';

#
# the pages and emails
#
my $test = get_tester();
my %output;
foreach my $url ('/unearth', '/dancefinder-results?style=' . $contra->style_id) {
    $test->get_ok($url);
    $output{$url} = $test->content;
}
my $tt = Template->new( # like bin/send-weekly-schedule.pl
    INCLUDE_PATH => 'views',
    START_TAG    => '<%',
    END_TAG      => '%>',
    FILTERS      => bacds::Scheduler::Util::Escape->tt_filters,
);
foreach my $part (qw/html text/) {
    $tt->process("send-weekly-schedule/$part.tt" => {
        canonical_scheme => 'https',
        canonical_host   => 'bacds.org',
        events           => \@events,
        news_html        => [],
        news_text        => [],
        today_str        => 'today',
    }, \$output{"$part email"}) or die $tt->error;
}

like $output{'/unearth'},
    qr{Beavers \(<a class="quieter-link" href="https://ann\.example/">Ann</a>, Bob\)},
    'the main page still links the talent';

foreach my $where (sort keys %output) {
    my $text = $output{$where} =~ s/<[^>]*>//gr =~ s/\s+/ /gr;
    my $n = 0;
    foreach my $case (@cases) {
        my ($desc, undef, undef, $expected) = @$case;
        $n++;
        my ($got) = $text =~ /((?:Cal calling|Music by)(?:(?!\[end).)*?)[ -]*\[end $n\]/;
        is $got, $expected, "$where: $desc";
    }
}

done_testing;
