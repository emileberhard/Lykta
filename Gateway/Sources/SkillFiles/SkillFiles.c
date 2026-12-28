#include "SkillFiles.h"

static const unsigned char skill_md[] = {
#embed "../LyktaGateway/Skill/SKILL.md"
};
static const unsigned char layout_md[] = {
#embed "../LyktaGateway/Skill/references/layout.md"
};
static const unsigned char controls_md[] = {
#embed "../LyktaGateway/Skill/references/controls.md"
};
static const unsigned char notifications_md[] = {
#embed "../LyktaGateway/Skill/references/notifications.md"
};
static const unsigned char widgets_md[] = {
#embed "../LyktaGateway/Skill/references/widgets.md"
};
static const unsigned char agent_question_json[] = {
#embed "../LyktaGateway/Skill/examples/agent-question.json"
};
static const unsigned char ai_usage_json[] = {
#embed "../LyktaGateway/Skill/examples/ai-usage.json"
};
static const unsigned char app_review_json[] = {
#embed "../LyktaGateway/Skill/examples/app-review.json"
};
static const unsigned char homelab_json[] = {
#embed "../LyktaGateway/Skill/examples/homelab.json"
};
static const unsigned char jira_release_json[] = {
#embed "../LyktaGateway/Skill/examples/jira-release.json"
};
static const unsigned char living_room_json[] = {
#embed "../LyktaGateway/Skill/examples/living-room.json"
};
static const unsigned char movie_night_json[] = {
#embed "../LyktaGateway/Skill/examples/movie-night.json"
};
static const unsigned char orion_return_json[] = {
#embed "../LyktaGateway/Skill/examples/orion-return.json"
};
static const unsigned char pr_inbox_json[] = {
#embed "../LyktaGateway/Skill/examples/pr-inbox.json"
};
static const unsigned char printer_json[] = {
#embed "../LyktaGateway/Skill/examples/printer.json"
};
static const unsigned char puppy_potty_json[] = {
#embed "../LyktaGateway/Skill/examples/puppy-potty.json"
};
static const unsigned char recipe_steps_json[] = {
#embed "../LyktaGateway/Skill/examples/recipe-steps.json"
};
static const unsigned char shopping_list_json[] = {
#embed "../LyktaGateway/Skill/examples/shopping-list.json"
};
static const unsigned char solar_eclipse_json[] = {
#embed "../LyktaGateway/Skill/examples/solar-eclipse.json"
};
static const unsigned char steps_widget_json[] = {
#embed "../LyktaGateway/Skill/examples/widgets/steps-widget.json"
};
static const unsigned char water_widget_json[] = {
#embed "../LyktaGateway/Skill/examples/widgets/water-widget.json"
};
static const unsigned char agent_update_json[] = {
#embed "../LyktaGateway/Skill/examples/notifications/agent-update.json"
};
static const unsigned char benchy_jpg[] = {
#embed "../LyktaGateway/Skill/examples/notifications/benchy.jpg"
};
static const unsigned char doorbell_json[] = {
#embed "../LyktaGateway/Skill/examples/notifications/doorbell.json"
};
static const unsigned char doorbell_wav[] = {
#embed "../LyktaGateway/Skill/examples/notifications/doorbell.wav"
};
static const unsigned char front_door_avatar_jpg[] = {
#embed "../LyktaGateway/Skill/examples/notifications/front-door-avatar.jpg"
};
static const unsigned char front_door_jpg[] = {
#embed "../LyktaGateway/Skill/examples/notifications/front-door.jpg"
};
static const unsigned char print_finished_json[] = {
#embed "../LyktaGateway/Skill/examples/notifications/print-finished.json"
};
static const unsigned char print_finished_wav[] = {
#embed "../LyktaGateway/Skill/examples/notifications/print-finished.wav"
};
static const unsigned char printer_avatar_jpg[] = {
#embed "../LyktaGateway/Skill/examples/notifications/printer-avatar.jpg"
};
static const unsigned char tests_passed_json[] = {
#embed "../LyktaGateway/Skill/examples/notifications/tests-passed.json"
};
static const unsigned char hello_json[] = {
#embed "../LyktaGateway/Skill/scripts/hello.json"
};
static const unsigned char lykta[] = {
#embed "../LyktaGateway/Skill/scripts/lykta"
};
static const unsigned char lykta_ps1[] = {
#embed "../LyktaGateway/Skill/scripts/lykta.ps1"
};

static const struct EmbeddedSkillFile files[] = {
    {"SKILL.md", skill_md, sizeof skill_md},
    {"references/layout.md", layout_md, sizeof layout_md},
    {"references/controls.md", controls_md, sizeof controls_md},
    {"references/notifications.md", notifications_md, sizeof notifications_md},
    {"references/widgets.md", widgets_md, sizeof widgets_md},
    {"examples/agent-question.json", agent_question_json, sizeof agent_question_json},
    {"examples/ai-usage.json", ai_usage_json, sizeof ai_usage_json},
    {"examples/app-review.json", app_review_json, sizeof app_review_json},
    {"examples/homelab.json", homelab_json, sizeof homelab_json},
    {"examples/jira-release.json", jira_release_json, sizeof jira_release_json},
    {"examples/living-room.json", living_room_json, sizeof living_room_json},
    {"examples/movie-night.json", movie_night_json, sizeof movie_night_json},
    {"examples/orion-return.json", orion_return_json, sizeof orion_return_json},
    {"examples/pr-inbox.json", pr_inbox_json, sizeof pr_inbox_json},
    {"examples/printer.json", printer_json, sizeof printer_json},
    {"examples/puppy-potty.json", puppy_potty_json, sizeof puppy_potty_json},
    {"examples/recipe-steps.json", recipe_steps_json, sizeof recipe_steps_json},
    {"examples/shopping-list.json", shopping_list_json, sizeof shopping_list_json},
    {"examples/solar-eclipse.json", solar_eclipse_json, sizeof solar_eclipse_json},
    {"examples/widgets/steps-widget.json", steps_widget_json, sizeof steps_widget_json},
    {"examples/widgets/water-widget.json", water_widget_json, sizeof water_widget_json},
    {"examples/notifications/agent-update.json", agent_update_json, sizeof agent_update_json},
    {"examples/notifications/benchy.jpg", benchy_jpg, sizeof benchy_jpg},
    {"examples/notifications/doorbell.json", doorbell_json, sizeof doorbell_json},
    {"examples/notifications/doorbell.wav", doorbell_wav, sizeof doorbell_wav},
    {"examples/notifications/front-door-avatar.jpg", front_door_avatar_jpg, sizeof front_door_avatar_jpg},
    {"examples/notifications/front-door.jpg", front_door_jpg, sizeof front_door_jpg},
    {"examples/notifications/print-finished.json", print_finished_json, sizeof print_finished_json},
    {"examples/notifications/print-finished.wav", print_finished_wav, sizeof print_finished_wav},
    {"examples/notifications/printer-avatar.jpg", printer_avatar_jpg, sizeof printer_avatar_jpg},
    {"examples/notifications/tests-passed.json", tests_passed_json, sizeof tests_passed_json},
    {"scripts/hello.json", hello_json, sizeof hello_json},
    {"scripts/lykta", lykta, sizeof lykta},
    {"scripts/lykta.ps1", lykta_ps1, sizeof lykta_ps1},
};

const struct EmbeddedSkillFile *embeddedSkillFiles(void) { return files; }
const size_t embeddedSkillFileCount = sizeof files / sizeof *files;
