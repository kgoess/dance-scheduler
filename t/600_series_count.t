use 5.16.0;
use warnings;

use Data::Dump qw/dump/;
use DateTime::Format::Strptime qw/strptime/;
use DateTime;
use JSON::MaybeXS qw/decode_json/;
use Plack::Test;
use Ref::Util qw/is_coderef/;
use Test::Differences qw/eq_or_diff/;
use Test::More tests => 5;

use bacds::Scheduler;
use bacds::Scheduler::Schema;
use bacds::Scheduler::Util::Test qw/setup_test_db get_tester/;
use bacds::Scheduler::Util::Time qw/get_now/;
use bacds::Scheduler::Util::Db qw/get_dbh/;



setup_test_db;
my $test = get_tester(auth => 1);
my $dbh = get_dbh();

my ($Event, $Styled_Event);
my ($Event_Id, $Styled_Event_Id);
my ($Style_Id);

$ENV{TEST_NOW} = 1651112285;
my $decoded;

# series
my $series_1 = {
    name       => 'Bree Mersday English',
    series_xid => 'BREE-MERS-ENG',
    frequency  => 'third Mersday',
    series_url => 'https://bacds.org/bree-mersday-eng',
};
$test->post_ok('/series/', $series_1);
$decoded = decode_json($test->content);
my $series_1_id = $decoded->{data}{series_id};
my $series_2 = {
    name       => 'Bywater Trewsday Contra',
    series_xid => 'BYWATER-TREW-CONTRA',
    frequency  => 'fourth Trewsday',
    series_url => 'https://bacds.org/bywater-trewsday-contra',
};
$test->post_ok('/series/', $series_2);
$decoded = decode_json($test->content);
my $series_2_id = $decoded->{data}{series_id};

# styles
my $style_1 = {
    name       => 'pipesmoking',
    frequency  => 'fourth Trewsday',
};
$test->post_ok('/style/', $style_1 );
$decoded = decode_json($test->content);
my $style_1_id = $decoded->{data}{style_id};
my $style_2 = {
    name       => 'maypole',
    frequency  => 'may morning',
};
$test->post_ok('/style/', $style_2 );
$decoded = decode_json($test->content);
my $style_2_id = $decoded->{data}{style_id};

# venues
my $venue = {
    vkey        => 'VXX',
    hall_name   => 'the hall',
    address     => '123 Sesame St.',
    city        => 'Gotham',
    zip         => '02134',
    directions  => 'how to get here',
    sidebar     => 'stuff in the sidebar',
    programmer_notes => 'blah blah',
    is_deleted  => 0,
};
$test->post_ok('/venue/', $venue );
$decoded = decode_json($test->content);
my $venue_id = $decoded->{data}{venue_id};

# callers
my $caller = {
    name => 'Rose Gamgee',
};
$test->post_ok('/caller/', $caller );
$decoded = decode_json($test->content);
my $caller_id = $decoded->{data}{caller_id};

# parent_orgs
my $parent_org = {
    full_name    => 'Bree Ambidextrous Cloth Dying',
    abbreviation => 'BACDS',
};
my $ffcds = {
    full_name => 'Fangorn Forest Country Dancer Society',
    abbreviation => 'FFCDS',
};
$test->post_ok('/parent_org/', $parent_org );
ok($test->success, 'created parent_org');
$decoded = decode_json($test->content);
my $parent_org_id = $decoded->{data}{parent_org_id};

$test->post_ok('/parent_org/', $ffcds );
ok($test->success, 'created FFCDS parent_org');
$decoded = decode_json($test->content);
my $ffcds_org_id = $decoded->{data}{parent_org_id};


my $event_1 = {
    start_date => "2022-05-01",
    start_time => "20:00",

    end_date => "2022-05-01",
    end_time => "22:00",

    short_desc  => "itsa shortdesc 1 無為 X&mdash;Y",
    is_canceled => 0,
    and_friends => 0,
    is_series_defaults => 0,
    synthetic_name => "ENGLISH this is first event",
    force_canon_ical => 0,
    series_id   => $series_1_id,
    style_id => [$style_1_id, $style_2_id],
    venue_id => $venue_id,
    caller_id => $caller_id,
    parent_org_id => $parent_org_id,
};
my $event_2 = {
    start_date => "2022-05-03",
    start_time => "20:00",

    end_date => "2022-05-03",
    end_time => "22:00",

    short_desc  => "event #2",
    is_canceled => 0,
    and_friends => 0,
    is_series_defaults => 0,
    synthetic_name => "ENGLISH this is second event in first series",
    force_canon_ical => 0,
    series_id   => $series_1_id,
    style_id => [$style_1_id, $style_2_id],
    venue_id => $venue_id,
    caller_id => $caller_id,
    parent_org_id => $parent_org_id,
};
my $event_3 = {
    start_date => "2022-05-02",
    start_time => "20:00",

    short_desc  => "new\nlines\nshortdesc",
    is_canceled => 0,
    and_friends => 0,
    is_series_defaults => 0,
    synthetic_name  => "CONTRA this is second event ﷽",
    force_canon_ical => 0,
    style_id => [$style_1_id],
    series_id   => $series_2_id,
    parent_org_id => $parent_org_id,
};
$test->post_ok('/event/', $event_1 );
$test->post_ok('/event/', $event_2 );
$test->post_ok('/event/', $event_3 );

basic_test();

sub basic_test {
  $test->get_ok('/series/');
}